import 'dart:async';
import 'dart:typed_data';

import 'package:picker_recovery/picker_recovery.dart';

import 'package:receipt_example/src/gateway.dart';
import 'package:receipt_example/src/host_store.dart';
import 'package:receipt_example/src/models.dart';

RecoveryReport emptyReport({
  List<PendingPick> pendingPicks = const <PendingPick>[],
  List<RecoveredCandidate> outstanding = const <RecoveredCandidate>[],
  bool upstreamEmpty = true,
  RecoveryBlock? blocked,
  String? upstreamError,
}) {
  return RecoveryReport(
    upstreamAvailable: true,
    upstreamEmpty: upstreamEmpty,
    upstreamError: upstreamError,
    outstanding: outstanding,
    pendingPicks: pendingPicks,
    blocked: blocked,
  );
}

PickContext contextFor({
  String key = 'draft-lunch/receipt',
  String hostId = 'host-1',
  String draftId = 'draft-lunch',
  int draftRevision = 3,
  String field = 'receipt',
}) {
  return PickContext(
    key: key,
    metadata: <String, Object?>{
      'hostId': hostId,
      'draftId': draftId,
      'draftRevision': draftRevision,
      'field': field,
    },
  );
}

PendingPick pendingPick({
  String requestId = 'request-1',
  PickSource source = PickSource.gallery,
  PickContext? context,
  DateTime? requestedAt,
  Duration ttl = const Duration(hours: 1),
}) {
  final DateTime requested = requestedAt ?? DateTime.now().toUtc();
  return PendingPick(
    requestId: requestId,
    source: source,
    context: context ?? contextFor(),
    requestedAt: requested,
    expiresAt: requested.add(ttl),
  );
}

StoredMedia storedMedia({
  String relativePath = 'objects/0123456789abcdef0123456789abcdef.media',
  int length = 4,
  String? ownerId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
}) {
  return StoredMedia(
    relativePath: relativePath,
    length: length,
    ownerId: ownerId,
  );
}

CandidateContext candidateContext({
  String requestId = 'request-1',
  PickContext? context,
  DateTime? requestedAt,
  Duration ttl = const Duration(hours: 1),
}) {
  final DateTime requested = requestedAt ?? DateTime.now().toUtc();
  return CandidateContext(
    requestId: requestId,
    context: context ?? contextFor(),
    requestedAt: requested,
    expiresAt: requested.add(ttl),
  );
}

RecoveredCandidate recoveredCandidate({
  String id = 'candidate-1',
  CandidateOutcome outcome = CandidateOutcome.candidate,
  List<CandidateContext>? contexts,
  StoredMedia? media,
  CopyState? copyState,
  DateTime? recoveredAt,
}) {
  final List<CandidateContext> contextList =
      contexts ?? <CandidateContext>[candidateContext()];
  final CopyState state = copyState ?? CopyState.complete;
  final StoredMedia? effectiveMedia =
      media ?? (state == CopyState.complete ? storedMedia() : null);
  return RecoveredCandidate(
    id: id,
    recoveredAt: recoveredAt ?? DateTime.now().toUtc(),
    outcome: outcome,
    candidateContexts: contextList,
    media: effectiveMedia,
    copyState: state,
  );
}

/// In-memory host storage for widget tests. The controller still uses the
/// same public methods as the real file-backed store.
final class MemoryHostStorage implements HostStorage {
  HostState state = HostState.fresh().copyWith(installId: 'host-1');
  final Map<String, Uint8List> files = <String, Uint8List>{};
  int _nextId = 1;

  @override
  Future<HostState> load() async => state;

  @override
  Future<void> save(HostState state) async {
    this.state = state;
  }

  @override
  Future<AttachmentRecord> saveAttachment({
    required String draftId,
    required Uint8List bytes,
    required String source,
    String? candidateId,
    String? requestId,
  }) async {
    final String id = 'attachment-${_nextId++}';
    final String relativePath = 'attachments/$draftId/$id.img';
    files[relativePath] = bytes;
    return AttachmentRecord(
      id: id,
      draftId: draftId,
      relativePath: relativePath,
      length: bytes.length,
      savedAt: DateTime.now().toUtc(),
      source: source,
      candidateId: candidateId,
      requestId: requestId,
    );
  }

  @override
  Future<Uint8List?> readAttachment(AttachmentRecord record) async =>
      files[record.relativePath];

  @override
  Future<void> deleteAttachment(AttachmentRecord record) async {
    files.remove(record.relativePath);
  }
}

/// Host storage that can fail or pause writes on purpose.
///
/// Every other call is delegated to the real store, so the controller is
/// still exercised against durable files.
final class FaultyHostStorage implements HostStorage {
  FaultyHostStorage(this.inner);

  final HostStorage inner;
  int saveCalls = 0;

  /// Throws on exactly this save call number (1-based).
  int? failOnSaveCall;
  bool failAllSaves = false;
  Completer<void>? saveGate;

  @override
  Future<HostState> load() => inner.load();

  @override
  Future<void> save(HostState state) async {
    saveCalls++;
    if (saveGate != null) {
      await saveGate!.future;
    }
    if (failAllSaves || failOnSaveCall == saveCalls) {
      throw StateError('injected host save failure');
    }
    await inner.save(state);
  }

  @override
  Future<AttachmentRecord> saveAttachment({
    required String draftId,
    required Uint8List bytes,
    required String source,
    String? candidateId,
    String? requestId,
  }) => inner.saveAttachment(
    draftId: draftId,
    bytes: bytes,
    source: source,
    candidateId: candidateId,
    requestId: requestId,
  );

  @override
  Future<Uint8List?> readAttachment(AttachmentRecord record) =>
      inner.readAttachment(record);

  @override
  Future<void> deleteAttachment(AttachmentRecord record) =>
      inner.deleteAttachment(record);
}

/// Controlled gateway. No plugin internals are mocked.
final class FakeGateway implements PickerRecoveryGateway {
  int initializeCalls = 0;
  int pickCalls = 0;
  int recoverCalls = 0;
  int inspectCalls = 0;
  int acceptCalls = 0;
  int discardCalls = 0;
  int retainCalls = 0;
  int abandonCalls = 0;
  int closeCalls = 0;
  int backupCalls = 0;
  int cleanupCalls = 0;

  RecoveryReport inspectReport = emptyReport();
  final List<RecoveryReport> recoverQueue = <RecoveryReport>[];
  PickOutcome pickOutcome = const PickCancelled();
  Completer<void>? pickGate;
  Uint8List mediaBytes = Uint8List.fromList(<int>[1, 2, 3, 4]);
  bool failReadMedia = false;
  ResolutionResult acceptResult = const ResolutionResult(
    ResolutionStatus.resolved,
  );
  ResolutionResult discardResult = const ResolutionResult(
    ResolutionStatus.resolved,
  );
  ResolutionResult retainResult = const ResolutionResult(
    ResolutionStatus.resolved,
    media: null,
  );
  ResolutionResult abandonResult = const ResolutionResult(
    ResolutionStatus.resolved,
  );
  Object? initializeError;
  Object? recoverError;
  Object? acceptError;
  Object? retainError;

  /// When true, [retainError] is thrown after the package committed retention.
  bool retainCommitsBeforeError = false;

  /// When true, [acceptError] is thrown after the candidate is resolved and
  /// its media is consumed, modelling an uncertain commit.
  bool acceptCommitsBeforeError = false;

  /// True once a destructive accept consumed the package media copy.
  bool mediaConsumed = false;
  StoredMedia? retainMedia;

  @override
  Future<void> initialize() async {
    initializeCalls++;
    if (initializeError != null) {
      throw initializeError!;
    }
  }

  @override
  Future<PickOutcome> pickImage({
    required PickSource source,
    required PickContext context,
  }) async {
    pickCalls++;
    if (pickGate != null) {
      await pickGate!.future;
    }
    return pickOutcome;
  }

  @override
  Future<RecoveryReport> recoverLostData() async {
    recoverCalls++;
    if (recoverError != null) {
      throw recoverError!;
    }
    if (recoverQueue.isNotEmpty) {
      return recoverQueue.removeAt(0);
    }
    return inspectReport;
  }

  @override
  Future<RecoveryReport> inspectOutstanding() async {
    inspectCalls++;
    return inspectReport;
  }

  @override
  Future<Uint8List> readMedia(StoredMedia media) async {
    if (failReadMedia || mediaConsumed) {
      throw const MediaAccessException();
    }
    return mediaBytes;
  }

  void _markResolved(String candidateId) {
    inspectReport = RecoveryReport(
      upstreamAvailable: inspectReport.upstreamAvailable,
      upstreamEmpty: inspectReport.upstreamEmpty,
      upstreamError: inspectReport.upstreamError,
      outstanding: inspectReport.outstanding
          .where((RecoveredCandidate candidate) => candidate.id != candidateId)
          .toList(),
      pendingPicks: inspectReport.pendingPicks,
      blocked: inspectReport.blocked,
    );
  }

  @override
  Future<ResolutionResult> accept(
    String candidateId, {
    required String requestId,
  }) async {
    acceptCalls++;
    if (acceptError != null) {
      if (acceptCommitsBeforeError) {
        _markResolved(candidateId);
        mediaConsumed = true;
      }
      throw acceptError!;
    }
    final ResolutionResult result = acceptResult;
    switch (result.status) {
      case ResolutionStatus.resolved:
        _markResolved(candidateId);
        mediaConsumed = true;
      case ResolutionStatus.mediaCleanupFailed:
        _markResolved(candidateId);
      case ResolutionStatus.alreadyResolved:
        _markResolved(candidateId);
      case ResolutionStatus.mediaUnavailable:
      case ResolutionStatus.notFound:
        break;
    }
    return result;
  }

  @override
  Future<ResolutionResult> discard(String candidateId) async {
    discardCalls++;
    if (discardResult.status == ResolutionStatus.resolved) {
      _markResolved(candidateId);
      // Discard deletes the package media copy.
      mediaConsumed = true;
    }
    return discardResult;
  }

  @override
  Future<ResolutionResult> retain(String candidateId) async {
    retainCalls++;
    if (retainError != null) {
      if (retainCommitsBeforeError) {
        _markResolved(candidateId);
      }
      throw retainError!;
    }
    final ResolutionResult result = ResolutionResult(
      retainResult.status,
      media: retainMedia ?? retainResult.media,
    );
    if (result.status == ResolutionStatus.resolved ||
        result.status == ResolutionStatus.alreadyResolved) {
      _markResolved(candidateId);
    }
    return result;
  }

  @override
  Future<ResolutionResult> abandon(String requestId) async {
    abandonCalls++;
    return abandonResult;
  }

  @override
  Future<CleanupReport> cleanup({bool deleteExpiredRequests = false}) async {
    cleanupCalls++;
    return const CleanupReport();
  }

  @override
  Future<void> recoverJournalFromBackup() async {
    backupCalls++;
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }
}
