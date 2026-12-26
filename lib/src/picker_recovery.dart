import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'adapter/image_picker_adapter.dart';
import 'coordinator/cleanup_report.dart';
import 'coordinator/recovery_coordinator.dart';
import 'coordinator/recovery_report.dart';
import 'exceptions.dart';
import 'media.dart';
import 'pick_context.dart';
import 'pick_outcome.dart';
import 'pick_source.dart';
import 'resolution.dart';

String _joinPath(String base, String name) =>
    '$base${Platform.pathSeparator}$name';

/// Recovers a single image picked from the camera or the gallery when Android
/// destroyed the host process before the result reached the app.
///
/// One instance owns one private root. Create it, call [initialize] once, then
/// use the operations below. One application process must own the picker
/// exclusively: do not use `image_picker` directly, or a second recovery
/// owner, even with a different root. Android keeps a single destructive
/// lost-data slot shared by every picker call in the process. A recovered
/// payload is always a candidate: the upstream API carries no request
/// identity, so the application must check the current account and draft and
/// ask the user before calling [accept].
///
/// Recovery is Android only. Elsewhere an ordinary [pickImage] still works
/// through `image_picker`, but [recoverLostData] reports that upstream is
/// unavailable without reading the plugin.
///
/// Nothing is read at startup automatically. [initialize] only opens durable
/// state, and [inspectOutstanding] only reads the journal.
///
/// Example:
///
/// ```dart
/// final PickerRecovery recovery = PickerRecovery();
/// await recovery.initialize();
/// final PickOutcome outcome = await recovery.pickImage(
///   source: PickSource.gallery,
///   context: PickContext(key: 'draft-42/receipt'),
/// );
/// // After a restart:
/// final RecoveryReport report = await recovery.recoverLostData();
/// for (final RecoveredCandidate candidate in report.outstanding) {
///   if (candidate.copyState == CopyState.complete) {
///     final Uint8List bytes = await recovery.readMedia(candidate.media!);
///     // Check the account and draft, show the image, then confirm.
///   }
/// }
/// ```
final class PickerRecovery {
  /// Creates a recovery owner.
  ///
  /// [directory] is one private root. When it is omitted, the package uses
  /// `picker_recovery` under the platform application support directory,
  /// which is app-private persistent storage on Android. [requestTtl] bounds
  /// how long a pending pick stays plausible; [resolvedRetention] bounds how
  /// long acknowledged tombstones are kept.
  PickerRecovery({
    Directory? directory,
    this.requestTtl = const Duration(hours: 24),
    this.resolvedRetention = const Duration(days: 7),
  }) {
    _directory = directory;
  }

  /// How long a pending request stays plausible for correlation.
  final Duration requestTtl;

  /// How long acknowledged records are kept as tombstones.
  final Duration resolvedRetention;

  Directory? _directory;
  RecoveryCoordinator? _coordinator;
  Future<void>? _initialization;
  Future<void>? _closing;
  bool _closed = false;

  /// Opens the journal and media stores. Safe to call repeatedly.
  ///
  /// This never launches the picker and never reads lost data. Throws
  /// [RecoveryStorageException] when stored state is unsupported, corrupted
  /// or unavailable. A degraded backup generation loads read-only instead;
  /// [recoverJournalFromBackup] is the explicit repair. Original files are
  /// preserved.
  Future<void> initialize() {
    if (_closed) {
      throw StateError('picker recovery is closed');
    }
    final RecoveryCoordinator? coordinator = _coordinator;
    if (coordinator != null) {
      return coordinator.initialize();
    }
    final Future<void>? inFlight = _initialization;
    if (inFlight != null) {
      return inFlight;
    }
    late final Future<void> future;
    future = _open().whenComplete(() {
      if (identical(_initialization, future)) {
        _initialization = null;
      }
    });
    _initialization = future;
    return future;
  }

  Future<void> _open() async {
    Directory? root = _directory;
    if (root == null) {
      final Directory support;
      try {
        support = await getApplicationSupportDirectory();
      } catch (error) {
        // A missing plugin or a failed platform call is a storage failure.
        // Programming errors are not masked.
        if (error is Error) {
          rethrow;
        }
        throw const RecoveryStorageException(
          RecoveryStorageFailure.unavailable,
        );
      }
      root = Directory(_joinPath(support.path, 'picker_recovery'));
      _directory = root;
    }
    final RecoveryCoordinator coordinator = RecoveryCoordinator(
      directory: root,
      adapter: ImagePickerAdapter(),
      requestTtl: requestTtl,
      resolvedRetention: resolvedRetention,
    );
    await coordinator.initialize();
    if (_closed) {
      await coordinator.close();
      throw StateError('picker recovery is closed');
    }
    _coordinator = coordinator;
  }

  RecoveryCoordinator get _ready {
    final RecoveryCoordinator? coordinator = _coordinator;
    if (coordinator == null) {
      throw StateError('picker recovery is not initialized');
    }
    return coordinator;
  }

  /// Launches one single-image pick and journals its request first.
  ///
  /// Returns [PickCompleted] with an ephemeral picker path, [PickCancelled] for
  /// a normal empty result, or [PickFailed] with the upstream error. The
  /// returned path is owned by the platform picker cache: copy it before
  /// relying on it. A recovered durable file is a different value, exposed as
  /// `RecoveredCandidate.media` through recovery.
  Future<PickOutcome> pickImage({
    required PickSource source,
    required PickContext context,
  }) async => _ready.pickImage(source: source, context: context);

  /// Reads lost data once and reconciles it with the journal.
  ///
  /// This is the only destructive upstream read. Call it explicitly after a
  /// restart, never at startup automatically. An empty read is not a
  /// cancellation and preserves pending state. Concurrent callers share one
  /// read.
  ///
  /// Recovery can run before the picker's activity-result handler stores the
  /// result. Treat an empty report as "not yet", keep the pending request and
  /// offer an explicit retry after the UI resumes.
  Future<RecoveryReport> recoverLostData() async => _ready.recoverLostData();

  /// Reads outstanding state without touching upstream.
  ///
  /// Use this after [initialize] to show what survived a restart. It never
  /// consumes a picker result. The report is built from durable journal
  /// records plus a candidate that exists only in this process because a
  /// journal write failed; it never performs a new upstream read.
  Future<RecoveryReport> inspectOutstanding() async => _ready.inspect();

  /// Returns the bytes of one verified package-owned recovered file.
  ///
  /// [media] must be a durable reference that was issued by this recovery
  /// owner, for example from [inspectOutstanding], [recoverLostData] or
  /// [retain]. A reference constructed from a path and length alone, or one
  /// issued by another root, is rejected with [MediaAccessException]. Invalid
  /// layouts, traversal, symbolic-link escapes and missing files are rejected
  /// the same way. The bytes are a copy; the package file is unchanged.
  Future<Uint8List> readMedia(StoredMedia media) async =>
      _ready.readMedia(media);

  /// Acknowledges a candidate for one explicitly chosen request.
  ///
  /// Check the account and draft first and confirm the association with the
  /// user: a context is only a candidate. The decision is persisted before any
  /// package-owned deletion attempt, so save what you need before calling this.
  ///
  /// [accept] and [retain] are mutually exclusive terminal decisions. If the
  /// application wants to keep the file, call [retain] instead; it keeps the
  /// media without associating it. [discard] is the explicit rejection.
  ///
  /// Returns [ResolutionStatus.mediaUnavailable] without changing anything
  /// when the candidate has no complete, readable durable copy.
  ///
  /// Returns [ResolutionStatus.mediaCleanupFailed] when the decision was
  /// persisted but safe deletion could not be established. The package copy may
  /// remain on disk; keep your own durable copy before treating the decision as
  /// physically complete.
  ///
  /// The copy is checked with a bounded read probe before the decision. That
  /// proves readability at decision time; it does not lock the file against
  /// another process outside the single-owner rule.
  Future<ResolutionResult> accept(
    String candidateId, {
    required String requestId,
  }) async => _ready.accept(candidateId, requestId: requestId);

  /// Rejects a candidate and attempts package-copy deletion after persisting the
  /// decision.
  ///
  /// Use this for a candidate the user did not pick or that cannot be used.
  /// It still resolves a candidate whose copy is incomplete or unreadable.
  /// A [ResolutionStatus.mediaCleanupFailed] result means the decision is
  /// persisted but safe deletion could not be established; the package copy may
  /// remain. [retain] is the keep operation.
  Future<ResolutionResult> discard(String candidateId) async =>
      _ready.discard(candidateId);

  /// Keeps a candidate's media for the caller without associating it.
  ///
  /// This is the only keep operation. The package protects the copy from
  /// package deletion and does not delete it during cleanup. [accept] and
  /// [retain] are mutually exclusive terminal decisions.
  ///
  /// Retaining does not close the correlated request. A pending request stays
  /// pending until [accept], [discard] or [abandon] resolves or closes it.
  ///
  /// Returns [ResolutionStatus.mediaUnavailable] when no complete, readable
  /// copy exists. The check is a bounded read probe before the decision, not a
  /// lock on the file.
  Future<ResolutionResult> retain(String candidateId) async =>
      _ready.retain(candidateId);

  /// Stops waiting for one pending request.
  ///
  /// The request remains as a correlation barrier. An outstanding candidate is
  /// not resolved by this call.
  Future<ResolutionResult> abandon(String requestId) async =>
      _ready.abandon(requestId);

  /// Explicitly continues from a degraded backup generation.
  ///
  /// Never automatic. Re-check every replayed record before acknowledging it
  /// again.
  Future<void> recoverJournalFromBackup() async =>
      _ready.recoverJournalFromBackup();

  /// Removes expired tombstones and optionally expired requests.
  ///
  /// Destructive work never runs on a degraded journal. Referenced media is
  /// never deleted, and unreferenced media is reported for reconciliation
  /// instead of being deleted. Missing media and incomplete copies are
  /// reported, never repaired.
  Future<CleanupReport> cleanup({bool deleteExpiredRequests = false}) async =>
      _ready.cleanup(deleteExpiredRequests: deleteExpiredRequests);

  /// Releases the owner and both stores. Idempotent.
  ///
  /// Waits for an in-flight pick or recovery. Later operations fail.
  Future<void> close() {
    return _closing ??= _close();
  }

  Future<void> _close() async {
    _closed = true;
    final Future<void>? initialization = _initialization;
    if (initialization != null) {
      try {
        await initialization;
      } catch (_) {
        // A failed open is reported to its caller, not by close.
      }
    }
    final RecoveryCoordinator? coordinator = _coordinator;
    if (coordinator != null) {
      await coordinator.close();
    }
  }
}
