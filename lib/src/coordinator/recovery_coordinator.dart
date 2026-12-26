import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../candidate.dart';
import '../exceptions.dart';
import '../journal/file_journal_store.dart';
import '../journal/journal_exceptions.dart' as journal;
import '../journal/journal_records.dart';
import '../journal/journal_store.dart';
import '../media.dart';
import '../media/file_media_store.dart';
import '../media/media_exceptions.dart';
import '../media/media_store.dart';
import '../pick_context.dart';
import '../pick_outcome.dart';
import '../pick_source.dart';
import '../resolution.dart';
import 'cleanup_report.dart';
import 'picker_adapter.dart';
import 'recovery_report.dart';

String _joinPath(String base, String name) =>
    '$base${Platform.pathSeparator}$name';

/// Owns one private journal and media root and serializes recovery state
/// changes.
///
/// The coordinator is internal in this phase. It never claims that a recovered
/// file belongs to a request: classification only names plausible contexts and
/// every acknowledgement is an explicit caller decision.
final class RecoveryCoordinator {
  /// Creates a coordinator over one private root.
  ///
  /// [adapter] is required until the platform binding exists. [journalStore]
  /// and [mediaStore] are advanced injection points; their roots must be
  /// independent and owned by the caller. [clock] and [idGenerator] are
  /// deterministic test seams.
  RecoveryCoordinator({
    required Directory directory,
    required this.adapter,
    this.requestTtl = const Duration(hours: 24),
    this.resolvedRetention = const Duration(days: 7),
    JournalStore? journalStore,
    MediaStore? mediaStore,
    DateTime Function()? clock,
    String Function()? idGenerator,
  }) : _journalStore =
           journalStore ??
           FileJournalStore(Directory(_joinPath(directory.path, 'journal'))),
       _mediaStore =
           mediaStore ??
           FileMediaStore(Directory(_joinPath(directory.path, 'media'))),
       _clock = clock ?? DateTime.now,
       _idGenerator = idGenerator ?? _defaultIdGenerator;

  /// How long a pending request stays plausible.
  final Duration requestTtl;

  /// How long acknowledged records are kept as tombstones.
  final Duration resolvedRetention;

  final JournalStore _journalStore;
  final MediaStore _mediaStore;
  final PickerAdapter adapter;
  final DateTime Function() _clock;
  final String Function() _idGenerator;

  Future<void> _tail = Future<void>.value();
  JournalSnapshot? _snapshot;
  JournalState _lastKnownState = JournalState.empty();
  Future<void>? _initializeInFlight;
  Future<RecoveryReport>? _recoveryInFlight;
  Completer<void>? _pickDone;
  final Map<String, CandidateRecord> _unpersistedCandidates =
      <String, CandidateRecord>{};
  String? _mediaStoreOwnerId;
  bool _pickActive = false;
  bool _recovering = false;
  bool _closed = false;
  bool _closing = false;
  bool _persistenceDegraded = false;
  String? _warning;

  /// Trustworthiness of the loaded journal, if it has been loaded.
  JournalHealth? get journalHealth => _snapshot?.health;

  /// Whether a journal write failed in this instance.
  bool get persistenceDegraded => _persistenceDegraded;

  /// The latest fixed, sanitized warning.
  String? get warning => _warning;

  /// Loads and validates the journal. Safe to call repeatedly.
  Future<void> initialize() {
    _checkNotClosed();
    if (_snapshot != null) {
      return Future<void>.value();
    }
    final Future<void>? inFlight = _initializeInFlight;
    if (inFlight != null) {
      return inFlight;
    }
    late final Future<void> future;
    future =
        _serialized(() async {
          _checkNotClosed();
          if (_snapshot == null) {
            await _loadLocked();
            await _ensureOwnerIdLocked();
          }
        }).whenComplete(() {
          if (identical(_initializeInFlight, future)) {
            _initializeInFlight = null;
          }
        });
    _initializeInFlight = future;
    return future;
  }

  /// Launches one single-image pick after durably journaling its request.
  Future<PickOutcome> pickImage({
    required PickSource source,
    required PickContext context,
  }) async {
    _checkNotClosed();
    late final RequestRecord request;
    await _serialized(() async {
      _checkNotClosed();
      await _ensureLoadedLocked();
      _requireWritableLocked();
      if (_pickActive) {
        throw const PickerRecoveryBusyException();
      }
      if (_recovering) {
        throw const PickerRecoveryBusyException();
      }
      final JournalState state = _snapshot!.state;
      final RequestRecord? pending = state.pendingRequest;
      if (pending != null) {
        throw PickerRecoveryBusyException(blockingId: pending.id);
      }
      final CandidateRecord? outstanding = _firstOutstanding(state);
      if (outstanding != null) {
        throw PickerRecoveryBusyException(blockingId: outstanding.id);
      }
      final DateTime now = _clock().toUtc();
      request = RequestRecord(
        id: _idGenerator(),
        source: source,
        context: context,
        requestedAt: now,
        expiresAt: now.add(requestTtl),
      );
      try {
        _setSnapshot(
          await _journalStore.update(
            (JournalState current) =>
                current.withRecords(requests: <RequestRecord>[request]),
          ),
        );
        _persistenceDegraded = false;
      } on journal.JournalException {
        _snapshot = null;
        _persistenceDegraded = true;
        throw const RecoveryPersistenceException();
      } catch (error) {
        if (error is Error) {
          rethrow;
        }
        _snapshot = null;
        _persistenceDegraded = true;
        throw const RecoveryPersistenceException();
      }
      _pickActive = true;
      _pickDone = Completer<void>();
    });

    try {
      final String? path;
      try {
        path = await adapter.pickImage(source);
      } catch (error) {
        await _finishPick(request.id);
        return PickFailed(error);
      }
      await _finishPick(request.id);
      return path == null ? const PickCancelled() : PickCompleted(path: path);
    } finally {
      final Completer<void>? done = _pickDone;
      if (done != null && !done.isCompleted) {
        done.complete();
      }
    }
  }

  /// Reads lost data once and reconciles it with the journal.
  ///
  /// Concurrent callers share one in-flight destructive read. Recovery never
  /// runs automatically and never treats an empty read as a cancellation.
  Future<RecoveryReport> recoverLostData() async {
    _checkNotClosed();
    final Future<RecoveryReport>? inFlight = _recoveryInFlight;
    if (inFlight != null) {
      return inFlight;
    }
    late final Future<RecoveryReport> future;
    future = _recover().whenComplete(() {
      if (identical(_recoveryInFlight, future)) {
        _recoveryInFlight = null;
      }
    });
    _recoveryInFlight = future;
    return future;
  }

  /// Reports the journal state without reading upstream.
  ///
  /// Unlike [recoverLostData], this never calls the picker, so it is safe at
  /// startup after a restart. It lists outstanding candidates and pending
  /// requests from durable state, plus a candidate that only exists in this
  /// process because a journal write failed.
  Future<RecoveryReport> inspect() => _serialized(() async {
    _checkNotClosed();
    await _ensureLoadedLocked();
    return _buildReport(state: _snapshot!.state, upstreamEmpty: true);
  });

  /// Accepts a candidate for one explicitly chosen request.
  ///
  /// [requestId] must be one of the candidate contexts. The resolution is
  /// persisted before owned media is deleted. Use [retain] to keep the media
  /// instead.
  ///
  /// Returns [ResolutionStatus.mediaUnavailable] without changing anything
  /// when the candidate has no complete, readable durable copy.
  Future<ResolutionResult> accept(
    String candidateId, {
    required String requestId,
  }) => _serialized(() async {
    _checkNotClosed();
    await _ensureLoadedLocked();
    _requireWritableLocked();
    final JournalState state = _snapshot!.state;
    final CandidateRecord? candidate = _candidateFor(candidateId, state);
    if (candidate == null) {
      return const ResolutionResult(ResolutionStatus.notFound);
    }
    if (candidate.isResolved) {
      return const ResolutionResult(ResolutionStatus.alreadyResolved);
    }
    if (!candidate.contexts.any(
      (CandidateContext context) => context.requestId == requestId,
    )) {
      throw ArgumentError.value(
        requestId,
        'requestId',
        'is not a context of the candidate',
      );
    }
    final ResolutionResult? unavailable = await _unusableCopy(candidate);
    if (unavailable != null) {
      return unavailable;
    }
    final RequestRecord? request = state.requestById(requestId);
    final DateTime now = _nowAfter(candidate.recoveredAt);
    final CandidateRecord resolved = _withResolution(
      candidate,
      resolution: CandidateResolution.accepted,
      resolvedAt: now,
      acceptedRequestId: requestId,
    );
    final RequestRecord? acceptedRequest = request == null
        ? null
        : request.status == RequestStatus.accepted
        ? request
        : RequestRecord(
            id: request.id,
            source: request.source,
            context: request.context,
            requestedAt: request.requestedAt,
            expiresAt: request.expiresAt,
            status: RequestStatus.accepted,
            closedAt: _timeAfter(now, request.requestedAt),
          );
    await _commitOrThrow(
      JournalState(
        requests: <RequestRecord>[
          for (final RequestRecord entry in state.requests)
            if (entry.id != requestId) entry,
          ?acceptedRequest,
        ],
        candidates: <CandidateRecord>[
          for (final CandidateRecord entry in state.candidates)
            if (entry.id != candidateId) entry,
          resolved,
        ],
      ),
    );
    _unpersistedCandidates.remove(candidateId);
    return _deleteResolvedMedia(
      resolved.media,
      excludingCandidateId: candidateId,
    );
  });

  /// Rejects a candidate. Owned media is deleted after the decision is
  /// persisted. Use [retain] to keep the media instead.
  Future<ResolutionResult> discard(String candidateId) => _serialized(() async {
    _checkNotClosed();
    await _ensureLoadedLocked();
    _requireWritableLocked();
    final JournalState state = _snapshot!.state;
    final CandidateRecord? candidate = _candidateFor(candidateId, state);
    if (candidate == null) {
      return const ResolutionResult(ResolutionStatus.notFound);
    }
    if (candidate.isResolved) {
      return const ResolutionResult(ResolutionStatus.alreadyResolved);
    }
    final DateTime now = _nowAfter(candidate.recoveredAt);
    final CandidateRecord resolved = _withResolution(
      candidate,
      resolution: CandidateResolution.discarded,
      resolvedAt: now,
    );
    RequestRecord? discardedRequest;
    if (candidate.contexts.length == 1) {
      final RequestRecord? request = state.requestById(
        candidate.contexts.single.requestId,
      );
      if (request != null && request.status == RequestStatus.pending) {
        discardedRequest = RequestRecord(
          id: request.id,
          source: request.source,
          context: request.context,
          requestedAt: request.requestedAt,
          expiresAt: request.expiresAt,
          status: RequestStatus.discarded,
          closedAt: _timeAfter(now, request.requestedAt),
        );
      }
    }
    await _commitOrThrow(
      JournalState(
        requests: <RequestRecord>[
          for (final RequestRecord entry in state.requests)
            if (entry.id != discardedRequest?.id) entry,
          ?discardedRequest,
        ],
        candidates: <CandidateRecord>[
          for (final CandidateRecord entry in state.candidates)
            if (entry.id != candidateId) entry,
          resolved,
        ],
      ),
    );
    _unpersistedCandidates.remove(candidateId);
    return _deleteResolvedMedia(
      resolved.media,
      excludingCandidateId: candidateId,
    );
  });

  /// Resolves a candidate without associating it and transfers its media to
  /// the caller.
  ///
  /// A pending request correlated with the candidate is not closed by this
  /// call. It stays pending until accept, discard or abandon.
  ///
  /// Returns [ResolutionStatus.mediaUnavailable] without changing anything
  /// when the candidate has no complete, readable durable copy.
  Future<ResolutionResult> retain(String candidateId) => _serialized(() async {
    _checkNotClosed();
    await _ensureLoadedLocked();
    _requireWritableLocked();
    final JournalState state = _snapshot!.state;
    final CandidateRecord? candidate = _candidateFor(candidateId, state);
    if (candidate == null) {
      return const ResolutionResult(ResolutionStatus.notFound);
    }
    if (candidate.isResolved) {
      return const ResolutionResult(ResolutionStatus.alreadyResolved);
    }
    final ResolutionResult? unavailable = await _unusableCopy(candidate);
    if (unavailable != null) {
      return unavailable;
    }
    final StoredMedia? media = _own(candidate.media);
    if (media == null) {
      return const ResolutionResult(ResolutionStatus.mediaUnavailable);
    }
    try {
      await _mediaStore.protect(media);
    } on MediaException {
      throw const RecoveryStorageException(RecoveryStorageFailure.unavailable);
    }
    final DateTime now = _nowAfter(candidate.recoveredAt);
    final CandidateRecord resolved = _withResolution(
      candidate,
      resolution: CandidateResolution.retained,
      resolvedAt: now,
    );
    await _commitOrThrow(
      JournalState(
        requests: state.requests,
        candidates: <CandidateRecord>[
          for (final CandidateRecord entry in state.candidates)
            if (entry.id != candidateId) entry,
          resolved,
        ],
      ),
    );
    _unpersistedCandidates.remove(candidateId);
    return ResolutionResult(
      ResolutionStatus.resolved,
      media: _own(resolved.media),
    );
  });

  /// Stops waiting for one pending request.
  ///
  /// The request stays as a correlation barrier. An outstanding candidate is
  /// not resolved by this call.
  Future<ResolutionResult> abandon(String requestId) => _serialized(() async {
    _checkNotClosed();
    await _ensureLoadedLocked();
    _requireWritableLocked();
    final JournalState state = _snapshot!.state;
    final RequestRecord? request = state.requestById(requestId);
    if (request == null) {
      return const ResolutionResult(ResolutionStatus.notFound);
    }
    if (request.status != RequestStatus.pending) {
      return const ResolutionResult(ResolutionStatus.alreadyResolved);
    }
    final DateTime now = _clock().toUtc();
    final RequestRecord abandoned = RequestRecord(
      id: request.id,
      source: request.source,
      context: request.context,
      requestedAt: request.requestedAt,
      expiresAt: request.expiresAt,
      status: RequestStatus.abandoned,
      closedAt: _timeAfter(now, request.requestedAt),
    );
    await _commitOrThrow(
      JournalState(
        requests: <RequestRecord>[
          for (final RequestRecord entry in state.requests)
            if (entry.id != requestId) entry,
          abandoned,
        ],
        candidates: state.candidates,
      ),
    );
    return const ResolutionResult(ResolutionStatus.resolved);
  });

  /// Explicitly continues from a degraded backup generation.
  ///
  /// This is never automatic. Replayed records must be re-checked by the
  /// caller before they are acknowledged again.
  Future<void> recoverJournalFromBackup() => _serialized(() async {
    _checkNotClosed();
    await _ensureLoadedLocked();
    try {
      _setSnapshot(await _journalStore.recoverFromBackup());
    } on journal.JournalException catch (error) {
      throw _storageFailure(error);
    }
    _warning = null;
  });

  /// Removes resolved tombstones past retention and optionally expired
  /// requests.
  ///
  /// Destructive work never runs while the journal is degraded. The journal
  /// is reloaded before anything is deleted, so a stale snapshot cannot
  /// authorize deletion. Referenced media is never deleted. Unreferenced media
  /// is reported for reconciliation and is never removed by this method.
  /// Missing media and incomplete copies are reported, never repaired.
  Future<CleanupReport> cleanup({
    bool deleteExpiredRequests = false,
  }) => _serialized(() async {
    _checkNotClosed();
    // The cached snapshot is not authority for destructive work.
    await _loadLocked();
    await _ensureOwnerIdLocked();
    final DateTime now = _clock().toUtc();
    final JournalSnapshot snapshot = _snapshot!;
    final bool writable = snapshot.canWrite;
    final JournalState state = snapshot.state;
    final List<String> errors = <String>[];
    final List<String> missingMedia = <String>[];
    final List<String> incompleteCopies = <String>[];

    MediaInventory? inventory;
    try {
      inventory = await _mediaStore.inventory();
    } on MediaException {
      errors.add('the media inventory could not be read');
    }

    for (final CandidateRecord candidate in _outstandingRecords(state)) {
      final StoredMedia? media = candidate.media;
      if (candidate.copyState == CopyState.complete && media != null) {
        try {
          if (!await _mediaStore.exists(media)) {
            missingMedia.add(candidate.id);
          }
        } on MediaException {
          missingMedia.add(candidate.id);
        }
      } else if (candidate.copyState != CopyState.complete) {
        incompleteCopies.add(candidate.id);
      }
    }

    List<StoredMedia> unreferenced = const <StoredMedia>[];
    if (inventory != null) {
      final Set<String> referenced = <String>{
        for (final CandidateRecord candidate in state.candidates)
          if (candidate.media != null) candidate.media!.relativePath,
        // A complete copy held only by an unpersisted record is still a
        // reference this process knows about. A later read cannot prove it is
        // safe to delete.
        for (final CandidateRecord candidate in _unpersistedCandidates.values)
          if (candidate.media != null) candidate.media!.relativePath,
      };
      unreferenced = <StoredMedia>[
        for (final StoredMedia media in inventory.committed)
          if (!referenced.contains(media.relativePath)) media,
      ];
    }

    if (!writable) {
      return CleanupReport(
        journalWritable: false,
        unreferencedMedia: unreferenced,
        missingMediaCandidateIds: missingMedia,
        incompleteCopyCandidateIds: incompleteCopies,
        incompleteMediaEntries: inventory?.incomplete ?? 0,
        errors: <String>[
          ...errors,
          'the journal is read-only; nothing was deleted',
        ],
      );
    }

    int removedMedia = 0;
    final List<CandidateRecord> keptCandidates = <CandidateRecord>[];
    final List<String> removedCandidates = <String>[];
    final List<String> failedCandidates = <String>[];
    final List<String> refusedCandidates = <String>[];
    for (final CandidateRecord candidate in state.candidates) {
      if (candidate.resolution == CandidateResolution.unresolved) {
        keptCandidates.add(candidate);
        continue;
      }
      final DateTime resolvedAt = candidate.resolvedAt!;
      final bool expired = !now.isBefore(resolvedAt.add(resolvedRetention));
      bool mediaComplete = true;
      bool mediaRefused = false;
      final StoredMedia? media = candidate.media;
      if (media != null &&
          candidate.resolution != CandidateResolution.retained) {
        final StoredMedia? owned = _own(media);
        if (owned == null ||
            _hasLiveDeletionConflict(
              owned,
              excludingCandidateId: candidate.id,
            )) {
          mediaComplete = false;
          mediaRefused = true;
        } else {
          try {
            final MediaCleanupResult result = await _mediaStore.delete(owned);
            if (result.isDeleted) {
              removedMedia++;
            }
            mediaComplete = result.isComplete;
            mediaRefused = result.outcome == MediaCleanupOutcome.refused;
          } on MediaException {
            mediaComplete = false;
          }
        }
        if (!mediaComplete) {
          if (mediaRefused) {
            refusedCandidates.add(candidate.id);
          } else {
            failedCandidates.add(candidate.id);
          }
        }
      }
      if (expired && mediaComplete) {
        removedCandidates.add(candidate.id);
      } else {
        keptCandidates.add(candidate);
      }
    }

    final Set<String> referencedByKeptCandidates = <String>{
      for (final CandidateRecord candidate in keptCandidates)
        for (final CandidateContext context in candidate.contexts)
          context.requestId,
    };
    final List<RequestRecord> keptRequests = <RequestRecord>[];
    final List<String> removedRequests = <String>[];
    for (final RequestRecord request in state.requests) {
      final bool expired = !now.isBefore(request.expiresAt);
      final bool referenced = referencedByKeptCandidates.contains(request.id);
      bool remove = false;
      switch (request.status) {
        case RequestStatus.pending:
          remove = deleteExpiredRequests && expired && !referenced;
        case RequestStatus.abandoned:
          final bool newerPending = state.requests.any(
            (RequestRecord other) =>
                other.status == RequestStatus.pending &&
                other.id != request.id &&
                other.requestedAt.isAfter(request.requestedAt),
          );
          remove =
              deleteExpiredRequests && expired && !referenced && !newerPending;
        case RequestStatus.accepted:
        case RequestStatus.discarded:
          final DateTime closedAt = request.closedAt!;
          remove =
              !now.isBefore(closedAt.add(resolvedRetention)) && !referenced;
      }
      if (remove) {
        removedRequests.add(request.id);
      } else {
        keptRequests.add(request);
      }
    }

    List<String> persistedRemovedRequests = removedRequests;
    List<String> persistedRemovedCandidates = removedCandidates;
    if (removedRequests.isNotEmpty || removedCandidates.isNotEmpty) {
      try {
        _setSnapshot(
          await _journalStore.update(
            (_) => JournalState(
              requests: keptRequests,
              candidates: keptCandidates,
            ),
          ),
        );
        _persistenceDegraded = false;
      } catch (error) {
        if (error is Error) {
          rethrow;
        }
        _snapshot = null;
        _persistenceDegraded = true;
        errors.add('the journal cleanup could not be persisted');
        persistedRemovedRequests = const <String>[];
        persistedRemovedCandidates = const <String>[];
      }
    }

    return CleanupReport(
      removedRequestIds: List<String>.unmodifiable(persistedRemovedRequests),
      removedCandidateIds: List<String>.unmodifiable(
        persistedRemovedCandidates,
      ),
      removedMediaCount: removedMedia,
      unreferencedMedia: List<StoredMedia>.unmodifiable(unreferenced),
      missingMediaCandidateIds: List<String>.unmodifiable(missingMedia),
      incompleteCopyCandidateIds: List<String>.unmodifiable(incompleteCopies),
      incompleteMediaEntries: inventory?.incomplete ?? 0,
      mediaCleanupFailedCandidateIds: List<String>.unmodifiable(
        failedCandidates,
      ),
      mediaCleanupRefusedCandidateIds: List<String>.unmodifiable(
        refusedCandidates,
      ),
      errors: List<String>.unmodifiable(errors),
    );
  });

  /// Returns the bytes of one verified package-owned recovered file.
  ///
  /// The reference must come from this coordinator's journal or from a
  /// resolution result. Invalid layouts, traversal, symlink escapes, missing
  /// files and unrelated references are rejected.
  Future<Uint8List> readMedia(StoredMedia media) async {
    _checkNotClosed();
    try {
      return await _mediaStore.read(media);
    } on MediaException {
      throw const MediaAccessException();
    }
  }

  /// Releases the coordinator and both stores.
  ///
  /// Waits for an in-flight pick, recovery or initialization. Later calls
  /// fail. Closing twice is a no-op.
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closing = true;
    final Future<void>? initialization = _initializeInFlight;
    if (initialization != null) {
      try {
        await initialization;
      } catch (_) {
        // A failed load is reported to its caller, not by close.
      }
    }
    final Future<RecoveryReport>? recovery = _recoveryInFlight;
    if (recovery != null) {
      try {
        await recovery;
      } catch (_) {
        // A failed recovery is reported to its caller, not by close.
      }
    }
    final Completer<void>? pick = _pickDone;
    if (pick != null && !pick.isCompleted) {
      await pick.future;
    }
    await _serialized(() async {
      if (_closed) {
        return;
      }
      _closed = true;
      _closing = false;
      await _journalStore.close();
      await _mediaStore.close();
    });
  }

  // ---------------------------------------------------------------------------
  // Serialization and loading.
  // ---------------------------------------------------------------------------

  Future<T> _serialized<T>(Future<T> Function() action) {
    final Future<T> result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void _checkNotClosed() {
    if (_closed || _closing) {
      throw StateError('recovery coordinator is closed');
    }
  }

  Future<void> _loadLocked() async {
    try {
      _setSnapshot(await _journalStore.load());
    } on journal.JournalException catch (error) {
      throw _storageFailure(error);
    }
    if (_snapshot?.health == JournalHealth.degraded) {
      _warning =
          'the journal is running from a backup generation; reads and '
          'writes are disabled until an explicit journal recovery';
    }
  }

  Future<void> _ensureOwnerIdLocked() async {
    if (_mediaStoreOwnerId != null) {
      return;
    }
    try {
      _mediaStoreOwnerId = await _mediaStore.ownershipId();
    } on MediaException {
      throw const RecoveryStorageException(RecoveryStorageFailure.unavailable);
    }
  }

  RecoveryStorageException _storageFailure(journal.JournalException error) {
    if (error is journal.UnsupportedJournalVersionException) {
      return const RecoveryStorageException(
        RecoveryStorageFailure.unsupportedVersion,
      );
    }
    if (error is journal.JournalFormatException ||
        error is journal.JournalCorruptedException) {
      return const RecoveryStorageException(RecoveryStorageFailure.corrupted);
    }
    return const RecoveryStorageException(RecoveryStorageFailure.unavailable);
  }

  Future<void> _ensureLoadedLocked() async {
    if (_snapshot == null) {
      await _loadLocked();
    }
    await _ensureOwnerIdLocked();
  }

  void _setSnapshot(JournalSnapshot snapshot) {
    _snapshot = snapshot;
    _lastKnownState = snapshot.state;
  }

  void _requireWritableLocked() {
    if (_snapshot?.canWrite != true) {
      throw const RecoveryUnavailableException(
        RecoveryUnavailableReason.journalDegraded,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Picking.
  // ---------------------------------------------------------------------------

  Future<void> _finishPick(String requestId) async {
    try {
      await _serialized(() async {
        if (_closed) {
          return;
        }
        final JournalSnapshot? snapshot = _snapshot;
        if (snapshot == null) {
          // A previous failure left no trustworthy cache. The request stays on
          // disk until a later operation can read it.
          _persistenceDegraded = true;
          return;
        }
        final JournalState state = snapshot.state;
        if (state.requestById(requestId) == null) {
          return;
        }
        try {
          _setSnapshot(
            await _journalStore.update(
              (JournalState current) => JournalState(
                requests: <RequestRecord>[
                  for (final RequestRecord entry in current.requests)
                    if (entry.id != requestId) entry,
                ],
                candidates: current.candidates,
              ),
            ),
          );
          _persistenceDegraded = false;
        } on journal.JournalException {
          _snapshot = null;
          _persistenceDegraded = true;
        } catch (error) {
          if (error is Error) {
            rethrow;
          }
          _snapshot = null;
          _persistenceDegraded = true;
        }
      });
    } finally {
      _pickActive = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Recovery.
  // ---------------------------------------------------------------------------

  Future<RecoveryReport> _recover() async {
    RecoveryBlock? blocked;
    await _serialized(() async {
      _checkNotClosed();
      await _ensureLoadedLocked();
      if (_pickActive) {
        throw StateError(
          'recovery cannot run while a pick is active in this process',
        );
      }
      final JournalSnapshot snapshot = _snapshot!;
      if (snapshot.health == JournalHealth.degraded) {
        blocked = RecoveryBlock.journalDegraded;
        return;
      }
      if (!adapter.supportsLostDataRecovery) {
        blocked = RecoveryBlock.platformUnsupported;
        return;
      }
      if (_firstOutstanding(snapshot.state) != null) {
        blocked = RecoveryBlock.outstandingCandidate;
        return;
      }
      _recovering = true;
    });
    if (blocked != null) {
      return _buildReport(
        state: _lastKnownState,
        upstreamEmpty: true,
        blocked: blocked,
      );
    }

    final LostPickData lost;
    try {
      lost = await adapter.retrieveLostData();
    } catch (_) {
      _recovering = false;
      return _buildReport(
        state: _lastKnownState,
        upstreamEmpty: true,
        upstreamError: 'the picker could not read lost data',
      );
    }

    try {
      return await _serialized(() => _processLostData(lost));
    } finally {
      _recovering = false;
    }
  }

  Future<RecoveryReport> _processLostData(LostPickData lost) async {
    final DateTime now = _clock().toUtc();
    final JournalState state = _lastKnownState;
    if (lost.isEmpty) {
      return _buildReport(state: state, upstreamEmpty: true);
    }

    final String id = _idGenerator();
    final bool multiple = lost.files.length > 1;
    final String? sourcePath = lost.files.length == 1
        ? lost.files.single
        : null;

    CandidateOutcome outcome;
    List<CandidateContext> contexts = const <CandidateContext>[];
    CopyState initialCopy;
    String? localWarning;
    if (lost.files.isEmpty) {
      outcome = CandidateOutcome.unknown;
      initialCopy = CopyState.none;
    } else if (multiple) {
      outcome = CandidateOutcome.conflicting;
      initialCopy = CopyState.failed;
      localWarning =
          'multiple files were returned; none was attached because only one '
          'image is supported';
    } else {
      final _Classification classification = _classify(state, lost, now);
      outcome = classification.outcome;
      contexts = classification.contexts;
      initialCopy = CopyState.pending;
    }

    CandidateRecord candidate = CandidateRecord(
      id: id,
      recoveredAt: now,
      outcome: outcome,
      contexts: contexts,
      copyState: initialCopy,
    );
    final bool recorded = await _tryAppendCandidate(candidate);

    if (sourcePath != null) {
      StoredMedia? media;
      try {
        media = await _mediaStore.copyFrom(sourcePath);
      } on MediaException {
        media = null;
      } catch (error) {
        if (error is Error) {
          rethrow;
        }
        media = null;
      }
      candidate = CandidateRecord(
        id: id,
        recoveredAt: now,
        outcome: outcome,
        contexts: contexts,
        copyState: media == null ? CopyState.failed : CopyState.complete,
        media: media,
      );
      if (recorded) {
        await _tryReplaceCandidate(candidate);
      } else {
        _unpersistedCandidates[id] = candidate;
      }
      if (media == null) {
        localWarning = 'the recovered file could not be copied durably';
        _warning = localWarning;
      }
    }

    final CandidateRecord recordedCandidate = _candidateFor(
      id,
      _lastKnownState,
    )!;
    return _buildReport(
      state: _lastKnownState,
      upstreamEmpty: false,
      upstreamError: lost.files.isEmpty
          ? 'the picker reported an error without a recovered file'
          : null,
      newCandidates: <RecoveredCandidate>[
        recordedCandidate.toRecoveredCandidate(
          media: _own(recordedCandidate.media),
        ),
      ],
      warning: localWarning ?? _warning,
    );
  }

  Future<bool> _tryAppendCandidate(CandidateRecord candidate) async {
    try {
      _setSnapshot(
        await _journalStore.update(
          (JournalState current) =>
              current.withRecords(candidates: <CandidateRecord>[candidate]),
        ),
      );
      _persistenceDegraded = false;
      return true;
    } on journal.JournalException {
      _snapshot = null;
      _persistenceDegraded = true;
      _warning = 'a recovered payload could not be recorded durably';
      _unpersistedCandidates[candidate.id] = candidate;
      return false;
    } catch (error) {
      if (error is Error) {
        rethrow;
      }
      _snapshot = null;
      _persistenceDegraded = true;
      _warning = 'a recovered payload could not be recorded durably';
      _unpersistedCandidates[candidate.id] = candidate;
      return false;
    }
  }

  Future<bool> _tryReplaceCandidate(CandidateRecord candidate) async {
    try {
      _setSnapshot(
        await _journalStore.update(
          (JournalState current) => _replaceCandidate(current, candidate),
        ),
      );
      _persistenceDegraded = false;
      return true;
    } on journal.JournalException {
      _snapshot = null;
      _persistenceDegraded = true;
      _warning = 'a recovered payload could not be recorded durably';
      _unpersistedCandidates[candidate.id] = candidate;
      return false;
    } catch (error) {
      if (error is Error) {
        rethrow;
      }
      _snapshot = null;
      _persistenceDegraded = true;
      _warning = 'a recovered payload could not be recorded durably';
      _unpersistedCandidates[candidate.id] = candidate;
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Classification.
  // ---------------------------------------------------------------------------

  _Classification _classify(
    JournalState state,
    LostPickData lost,
    DateTime recoveredAt,
  ) {
    if (lost.kind != LostPickKind.image) {
      return const _Classification(CandidateOutcome.conflicting);
    }
    final List<RequestRecord> pool =
        <RequestRecord>[
          for (final RequestRecord request in state.requests)
            if (request.status == RequestStatus.pending ||
                request.status == RequestStatus.abandoned)
              request,
        ]..sort((RequestRecord a, RequestRecord b) {
          final int byTime = a.requestedAt.compareTo(b.requestedAt);
          return byTime != 0 ? byTime : a.id.compareTo(b.id);
        });
    if (pool.isEmpty) {
      return const _Classification(CandidateOutcome.orphaned);
    }
    final List<CandidateContext> contexts = <CandidateContext>[
      for (final RequestRecord request in pool)
        CandidateContext(
          requestId: request.id,
          context: request.context,
          requestedAt: request.requestedAt,
          expiresAt: request.expiresAt,
        ),
    ];
    final List<RequestRecord> active = pool
        .where(
          (RequestRecord request) => recoveredAt.isBefore(request.expiresAt),
        )
        .toList();
    if (active.isEmpty) {
      return _Classification(CandidateOutcome.expired, contexts);
    }
    if (pool.length == 1) {
      return _Classification(CandidateOutcome.candidate, contexts);
    }
    return _Classification(CandidateOutcome.ambiguous, contexts);
  }

  // ---------------------------------------------------------------------------
  // Resolution helpers.
  // ---------------------------------------------------------------------------

  /// Returns a refusal result when a candidate has no usable durable copy.
  ///
  /// An incomplete or failed copy never becomes a successful recovery, and a
  /// complete record whose file disappeared is no better. A resolved candidate
  /// is handled before this check, so an already consumed copy still reports
  /// idempotent success.
  Future<ResolutionResult?> _unusableCopy(CandidateRecord candidate) async {
    final StoredMedia? media = candidate.media;
    if (candidate.copyState != CopyState.complete || media == null) {
      return const ResolutionResult(ResolutionStatus.mediaUnavailable);
    }
    try {
      final StoredMedia? owned = await _ownedAsync(media);
      if (owned == null || !await _mediaStore.canRead(owned)) {
        return const ResolutionResult(ResolutionStatus.mediaUnavailable);
      }
    } on MediaException {
      return const ResolutionResult(ResolutionStatus.mediaUnavailable);
    }
    return null;
  }

  /// Binds a journal reference to this process's media store identity.
  ///
  /// An existing owner is never overwritten: a reference issued by another
  /// root must stay foreign so the read is refused instead of silently
  /// returning this root's bytes.
  StoredMedia? _own(StoredMedia? media) {
    if (media == null) {
      return null;
    }
    final String? ownerId = _mediaStoreOwnerId;
    if (ownerId == null || media.ownerId != null) {
      return media;
    }
    return StoredMedia(
      relativePath: media.relativePath,
      length: media.length,
      ownerId: ownerId,
    );
  }

  Future<StoredMedia?> _ownedAsync(StoredMedia? media) async {
    if (media == null) {
      return null;
    }
    _mediaStoreOwnerId ??= await _mediaStore.ownershipId();
    return _own(media);
  }

  Future<void> _commitOrThrow(JournalState next) async {
    try {
      _setSnapshot(await _journalStore.update((_) => next));
      _persistenceDegraded = false;
    } on journal.JournalRecoveryRequiredException {
      _snapshot = null;
      _persistenceDegraded = true;
      throw const RecoveryUnavailableException(
        RecoveryUnavailableReason.journalDegraded,
      );
    } on journal.JournalException {
      _snapshot = null;
      _persistenceDegraded = true;
      throw const RecoveryPersistenceException();
    } catch (error) {
      if (error is Error) {
        rethrow;
      }
      _snapshot = null;
      _persistenceDegraded = true;
      throw const RecoveryPersistenceException();
    }
  }

  bool _hasLiveDeletionConflict(
    StoredMedia media, {
    String? excludingCandidateId,
  }) {
    final String path = media.relativePath;
    for (final CandidateRecord candidate in _unpersistedCandidates.values) {
      if (candidate.id == excludingCandidateId) continue;
      if (candidate.media?.relativePath == path) {
        return true;
      }
    }
    for (final CandidateRecord candidate in _lastKnownState.candidates) {
      if (candidate.id == excludingCandidateId) continue;
      if (candidate.media?.relativePath != path) continue;
      if (candidate.resolution == CandidateResolution.unresolved ||
          candidate.resolution == CandidateResolution.retained) {
        return true;
      }
    }
    return false;
  }

  Future<ResolutionResult> _deleteResolvedMedia(
    StoredMedia? media, {
    String? excludingCandidateId,
  }) async {
    if (media == null) {
      return const ResolutionResult(ResolutionStatus.resolved);
    }
    final StoredMedia? owned = _own(media);
    if (owned == null) {
      return ResolutionResult(
        ResolutionStatus.mediaCleanupFailed,
        media: media,
      );
    }
    if (_hasLiveDeletionConflict(
      owned,
      excludingCandidateId: excludingCandidateId,
    )) {
      return ResolutionResult(
        ResolutionStatus.mediaCleanupFailed,
        media: owned,
      );
    }
    try {
      final MediaCleanupResult result = await _mediaStore.delete(owned);
      if (result.isComplete) {
        return const ResolutionResult(ResolutionStatus.resolved);
      }
      return ResolutionResult(
        ResolutionStatus.mediaCleanupFailed,
        media: owned,
      );
    } on MediaException {
      return ResolutionResult(
        ResolutionStatus.mediaCleanupFailed,
        media: owned,
      );
    }
  }

  CandidateRecord? _candidateFor(String id, JournalState state) =>
      _unpersistedCandidates[id] ?? state.candidateById(id);

  CandidateRecord? _firstOutstanding(JournalState state) {
    for (final CandidateRecord candidate in _outstandingRecords(state)) {
      return candidate;
    }
    return null;
  }

  List<CandidateRecord> _outstandingRecords(JournalState state) {
    final Map<String, CandidateRecord> records = <String, CandidateRecord>{
      for (final CandidateRecord candidate in state.candidates)
        candidate.id: candidate,
    };
    records.addAll(_unpersistedCandidates);
    final List<CandidateRecord> outstanding = <CandidateRecord>[
      for (final CandidateRecord candidate in records.values)
        if (candidate.resolution == CandidateResolution.unresolved) candidate,
    ]..sort((CandidateRecord a, CandidateRecord b) => a.id.compareTo(b.id));
    return outstanding;
  }

  CandidateRecord _withResolution(
    CandidateRecord candidate, {
    required CandidateResolution resolution,
    required DateTime resolvedAt,
    String? acceptedRequestId,
  }) => CandidateRecord(
    id: candidate.id,
    recoveredAt: candidate.recoveredAt,
    outcome: candidate.outcome,
    contexts: candidate.contexts,
    media: candidate.media,
    copyState: candidate.copyState,
    resolution: resolution,
    resolvedAt: resolvedAt,
    acceptedRequestId: acceptedRequestId,
  );

  JournalState _replaceCandidate(
    JournalState state,
    CandidateRecord candidate,
  ) => JournalState(
    requests: state.requests,
    candidates: <CandidateRecord>[
      for (final CandidateRecord entry in state.candidates)
        if (entry.id != candidate.id) entry,
      candidate,
    ],
  );

  DateTime _nowAfter(DateTime earlier) {
    final DateTime now = _clock().toUtc();
    return now.isBefore(earlier) ? earlier : now;
  }

  DateTime _timeAfter(DateTime time, DateTime earlier) =>
      time.isBefore(earlier) ? earlier : time;

  // ---------------------------------------------------------------------------
  // Reports.
  // ---------------------------------------------------------------------------

  RecoveryReport _buildReport({
    required JournalState state,
    required bool upstreamEmpty,
    String? upstreamError,
    List<RecoveredCandidate> newCandidates = const <RecoveredCandidate>[],
    String? warning,
    RecoveryBlock? blocked,
  }) {
    final DateTime now = _clock().toUtc();
    final List<PendingPick> pending = <PendingPick>[
      for (final RequestRecord request in state.requests)
        if (request.status == RequestStatus.pending)
          PendingPick(
            requestId: request.id,
            source: request.source,
            context: request.context,
            requestedAt: request.requestedAt,
            expiresAt: request.expiresAt,
          ),
    ];
    return RecoveryReport(
      upstreamAvailable: adapter.supportsLostDataRecovery,
      upstreamEmpty: upstreamEmpty,
      upstreamError: upstreamError,
      newCandidates: List<RecoveredCandidate>.unmodifiable(newCandidates),
      outstanding: List<RecoveredCandidate>.unmodifiable(<RecoveredCandidate>[
        for (final CandidateRecord candidate in _outstandingRecords(state))
          candidate.toRecoveredCandidate(media: _own(candidate.media)),
      ]),
      pendingPicks: List<PendingPick>.unmodifiable(pending),
      expiredRequestIds: List<String>.unmodifiable(<String>[
        for (final PendingPick pick in pending)
          if (pick.isExpiredAt(now)) pick.requestId,
      ]),
      persistenceDegraded: _persistenceDegraded,
      warning: warning,
      blocked: blocked,
    );
  }

  static final Random _random = Random.secure();

  static String _defaultIdGenerator() {
    final String time = DateTime.now()
        .toUtc()
        .microsecondsSinceEpoch
        .toRadixString(16);
    final String random = List<String>.generate(
      4,
      (int _) => _random.nextInt(1 << 16).toRadixString(16).padLeft(4, '0'),
    ).join();
    return 'pr_${time}_$random';
  }
}

final class _Classification {
  const _Classification(
    this.outcome, [
    this.contexts = const <CandidateContext>[],
  ]);

  final CandidateOutcome outcome;
  final List<CandidateContext> contexts;
}
