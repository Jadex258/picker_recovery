import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:picker_recovery/picker_recovery.dart';

import 'gateway.dart';
import 'host_store.dart';
import 'models.dart';

/// One recovered candidate plus the review state the host keeps for it.
final class CandidateView {
  CandidateView({
    required this.candidate,
    this.selectedRequestId,
    this.preview,
    this.previewError,
  });

  final RecoveredCandidate candidate;
  String? selectedRequestId;
  Uint8List? preview;
  String? previewError;

  bool get isComplete =>
      candidate.copyState == CopyState.complete && candidate.media != null;
}

/// All example state. One owner is used for the whole app lifetime.
final class ReceiptController extends ChangeNotifier {
  factory ReceiptController({
    required PickerRecoveryGateway gateway,
    required HostStorage hostStore,
    List<ExpenseDraft> drafts = ExpenseDraft.all,
    DateTime Function() clock = DateTime.now,
  }) {
    return ReceiptController._(gateway, hostStore, drafts, clock);
  }

  ReceiptController._(
    this._gateway,
    this._hostStore,
    this._drafts,
    this._clock,
  );

  final PickerRecoveryGateway _gateway;
  final HostStorage _hostStore;
  final List<ExpenseDraft> _drafts;
  final DateTime Function() _clock;

  HostState? _host;
  bool _starting = true;
  bool _busy = false;
  String? _actionLabel;
  String? _status;
  String? _error;
  String? _storageError;
  RecoveryReport? _report;
  PickOutcome? _pickOutcome;
  String? _ephemeralPath;
  Uint8List? _ephemeralPreview;
  List<CandidateView> _candidates = <CandidateView>[];
  final List<String> _notes = <String>[];

  bool get starting => _starting;
  bool get busy => _busy;
  String? get actionLabel => _actionLabel;
  String? get status => _status;
  String? get error => _error;
  String? get storageError => _storageError;
  RecoveryReport? get report => _report;
  PickOutcome? get pickOutcome => _pickOutcome;
  String? get ephemeralPath => _ephemeralPath;
  Uint8List? get ephemeralPreview => _ephemeralPreview;
  List<CandidateView> get candidates =>
      List<CandidateView>.unmodifiable(_candidates);
  List<String> get notes => List<String>.unmodifiable(_notes);
  bool get initialized => _host != null && !_starting && _storageError == null;
  HostState? get host => _host;
  List<ExpenseDraft> get drafts => List<ExpenseDraft>.unmodifiable(_drafts);

  ExpenseDraft get activeDraft =>
      ExpenseDraft.byId(_host?.activeDraftId ?? _drafts.first.id) ??
      _drafts.first;

  List<PendingPick> get pendingPicks =>
      _report?.pendingPicks ?? const <PendingPick>[];

  List<AttachmentRecord> get activeAttachments {
    final HostState? host = _host;
    if (host == null) {
      return const <AttachmentRecord>[];
    }
    return host.attachments
        .where((AttachmentRecord record) => record.draftId == activeDraft.id)
        .toList();
  }

  List<AttachmentRecord> attachmentsFor(ExpenseDraft draft) {
    final HostState? host = _host;
    if (host == null) {
      return const <AttachmentRecord>[];
    }
    return host.attachments
        .where((AttachmentRecord record) => record.draftId == draft.id)
        .toList();
  }

  List<RetainedReference> get retained =>
      _host?.retained ?? const <RetainedReference>[];

  /// Opens durable state and inspects it. Never reads lost data.
  Future<void> start() async {
    if (!_starting && _host != null) {
      return;
    }
    _starting = true;
    _storageError = null;
    _error = null;
    notifyListeners();
    try {
      _host = await _hostStore.load();
      await _gateway.initialize();
      final RecoveryReport report = await _gateway.inspectOutstanding();
      _applyReport(report);
      _status = report.hasUnresolvedWork
          ? 'Unresolved work survived the last run. Review it below.'
          : 'Ready. Attach a receipt or check for a lost pick.';
    } on RecoveryStorageException catch (error) {
      _storageError = _describeStorage(error);
    } catch (error) {
      _error = 'Private storage could not be opened: ${error.runtimeType}.';
    } finally {
      _starting = false;
      notifyListeners();
    }
  }

  Future<void> selectDraft(String draftId) async {
    if (_busy || _host == null || draftId == _host!.activeDraftId) {
      return;
    }
    if (ExpenseDraft.byId(draftId) == null) {
      return;
    }
    _host = _host!.copyWith(activeDraftId: draftId);
    await _hostStore.save(_host!);
    _status = 'Active draft is now ${activeDraft.title}.';
    notifyListeners();
  }

  Future<void> pick(PickSource source) async {
    if (!_begin(
      source == PickSource.camera ? 'Opening camera' : 'Opening gallery',
    )) {
      return;
    }
    try {
      final ExpenseDraft draft = activeDraft;
      final HostState host = _host!;
      final PickContext context = PickContext(
        key: '${draft.id}/receipt',
        metadata: <String, Object?>{
          'hostId': host.installId,
          'draftId': draft.id,
          'draftRevision': draft.revision,
          'field': 'receipt',
        },
      );
      final PickOutcome outcome = await _gateway.pickImage(
        source: source,
        context: context,
      );
      _pickOutcome = outcome;
      switch (outcome) {
        case PickCompleted(:final String path):
          _ephemeralPath = path;
          _ephemeralPreview = await File(path).readAsBytes();
          _status =
              'The picker returned an ephemeral copy. '
              'Save it to ${draft.title} before it disappears.';
        case PickCancelled():
          _status = 'Picker cancelled. Nothing was attached.';
        case PickFailed(:final Object error):
          _error =
              'The picker failed: ${error.runtimeType}. '
              'Your drafts are unchanged.';
      }
    } on PickerRecoveryBusyException catch (error) {
      _error =
          'Another pick or recovered image is still outstanding'
          '${error.blockingId == null ? '' : ' (${error.blockingId})'}.';
    } on RecoveryStorageException catch (error) {
      _storageError = _describeStorage(error);
    } catch (error) {
      _error = 'The pick could not be completed: ${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  Future<void> saveEphemeralToDraft() async {
    final String? path = _ephemeralPath;
    if (path == null || !_begin('Saving receipt')) {
      return;
    }
    try {
      final ExpenseDraft draft = activeDraft;
      final Uint8List bytes = await File(path).readAsBytes();
      final AttachmentRecord record = await _hostStore.saveAttachment(
        draftId: draft.id,
        bytes: bytes,
        source: 'ephemeral',
      );
      _host = _host!.copyWith(
        attachments: <AttachmentRecord>[..._host!.attachments, record],
      );
      await _hostStore.save(_host!);
      _ephemeralPath = null;
      _ephemeralPreview = null;
      _pickOutcome = null;
      _status = 'Receipt saved to ${draft.title}.';
    } catch (error) {
      _error =
          'The receipt could not be saved: ${error.runtimeType}. '
          'The picker copy is still shown.';
    } finally {
      _end();
    }
  }

  Future<void> checkForLostData() async {
    if (!_begin('Checking for a lost pick')) {
      return;
    }
    try {
      final RecoveryReport report = await _gateway.recoverLostData();
      _applyReport(report);
      final RecoveryBlock? block = report.blocked;
      if (block != null) {
        _status = _describeBlock(block);
      } else if (report.upstreamError != null) {
        _error = 'The picker reported an error. Pending work is kept.';
      } else if (report.upstreamEmpty) {
        _status =
            'Nothing returned yet. Pending work is kept. '
            'Check again later or abandon the pending request.';
      } else if (report.outstanding.isNotEmpty) {
        _status = 'A recovered image needs review. It is not attached yet.';
      } else {
        _status = 'The picker returned no image. Pending work is kept.';
      }
    } on RecoveryStorageException catch (error) {
      _storageError = _describeStorage(error);
    } on RecoveryUnavailableException {
      _error = 'Recovery is unavailable until the journal is repaired.';
    } catch (error) {
      _error = 'The lost pick could not be checked: ${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  void selectContext(String candidateId, String requestId) {
    final CandidateView? view = _viewFor(candidateId);
    if (view == null) {
      return;
    }
    view.selectedRequestId = requestId;
    _status =
        'Selected request $requestId for review. Nothing is attached yet.';
    notifyListeners();
  }

  Future<void> loadPreview(String candidateId) async {
    final CandidateView? view = _viewFor(candidateId);
    if (view == null ||
        view.candidate.media == null ||
        !_begin('Reading recovered image')) {
      return;
    }
    try {
      view.preview = await _gateway.readMedia(view.candidate.media!);
      view.previewError = null;
    } on MediaAccessException {
      view.preview = null;
      view.previewError = 'The recovered file is not readable.';
    } catch (error) {
      view.preview = null;
      view.previewError =
          'The recovered file could not be read: '
          '${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  /// The only path that may call `accept`.
  Future<void> confirmAttach(String candidateId) async {
    final CandidateView? view = _viewFor(candidateId);
    final String? requestId = view?.selectedRequestId;
    if (view == null || requestId == null) {
      _error = 'Choose a request context first.';
      notifyListeners();
      return;
    }
    if (!_begin('Attaching receipt')) {
      return;
    }
    AttachmentRecord? saved;
    try {
      // Recheck everything at confirmation time.
      final RecoveryReport fresh = await _gateway.inspectOutstanding();
      final RecoveredCandidate? candidate = _findCandidate(fresh, candidateId);
      if (candidate == null) {
        _applyReport(fresh);
        _error =
            'That recovered image is no longer outstanding. '
            'Nothing was attached.';
        return;
      }
      final CandidateContext? context = _contextFor(candidate, requestId);
      if (context == null) {
        _error =
            'The chosen request no longer belongs to this image. '
            'Nothing was attached.';
        return;
      }
      if (candidate.copyState != CopyState.complete ||
          candidate.media == null) {
        _error =
            'This image has no complete, readable copy. '
            'You can discard it or keep a copy if the package allows.';
        return;
      }
      final HostState host = _host!;
      final ExpenseDraft? draft = ExpenseDraft.byId(
        context.metadata['draftId'] as String? ?? '',
      );
      if (context.metadata['hostId'] != host.installId) {
        _error =
            'This image was picked by a different app installation. '
            'Nothing was attached.';
        return;
      }
      if (draft == null || draft.id != host.activeDraftId) {
        _error =
            'The active draft changed. Reselect '
            '${draft?.title ?? 'the original draft'} before attaching.';
        return;
      }
      if (context.metadata['field'] != 'receipt') {
        _error =
            'This image was picked for another field. Nothing was attached.';
        return;
      }
      if (context.metadata['draftRevision'] != draft.revision) {
        _error = 'The draft changed since the pick. Reselect it and try again.';
        return;
      }
      if (context.isExpiredAt(_clock().toUtc())) {
        _error =
            'The request expired. Nothing was attached. '
            'Discard the image or keep a copy.';
        return;
      }
      if (host.attachments.any(
        (AttachmentRecord record) => record.candidateId == candidateId,
      )) {
        _error = 'This image is already attached. Nothing was duplicated.';
        return;
      }

      final Uint8List bytes = await _gateway.readMedia(candidate.media!);
      saved = await _hostStore.saveAttachment(
        draftId: draft.id,
        bytes: bytes,
        source: 'recovered',
        candidateId: candidateId,
        requestId: requestId,
      );
      final ResolutionResult resolution = await _gateway.accept(
        candidateId,
        requestId: requestId,
      );
      switch (resolution.status) {
        case ResolutionStatus.resolved:
        case ResolutionStatus.alreadyResolved:
          _host = _host!.copyWith(
            attachments: <AttachmentRecord>[..._host!.attachments, saved],
          );
          await _hostStore.save(_host!);
          _status = resolution.status == ResolutionStatus.resolved
              ? 'Receipt attached to ${draft.title}.'
              : 'This image was already acknowledged. '
                    'The saved copy is attached to ${draft.title}.';
          saved = null;
        case ResolutionStatus.mediaUnavailable:
          _error =
              'The package could not confirm a readable copy. '
              'Nothing was attached.';
        case ResolutionStatus.mediaCleanupFailed:
          _host = _host!.copyWith(
            attachments: <AttachmentRecord>[..._host!.attachments, saved],
          );
          await _hostStore.save(_host!);
          _error =
              'The decision was saved, but package media cleanup failed. '
              'Run cleanup later.';
          saved = null;
        case ResolutionStatus.notFound:
          _error = 'The recovered image disappeared. Nothing was attached.';
      }
      final RecoveryReport after = await _gateway.inspectOutstanding();
      _applyReport(after);
    } on MediaAccessException {
      _error = 'The recovered file is not readable. Nothing was attached.';
    } on RecoveryStorageException catch (error) {
      _storageError = _describeStorage(error);
    } catch (error) {
      _error =
          'Attaching failed: ${error.runtimeType}. '
          'The recovered image is still unresolved.';
    } finally {
      if (saved != null) {
        // The host copy is not referenced by a committed attachment.
        await _hostStore.deleteAttachment(saved);
      }
      _end();
    }
  }

  Future<void> discard(String candidateId) async {
    if (!_begin('Discarding image')) {
      return;
    }
    try {
      final ResolutionResult result = await _gateway.discard(candidateId);
      _status = 'Discarded (${result.status.name}).';
      _applyReport(await _gateway.inspectOutstanding());
      _candidates.removeWhere(
        (CandidateView view) => view.candidate.id == candidateId,
      );
    } on RecoveryStorageException catch (error) {
      _storageError = _describeStorage(error);
    } catch (error) {
      _error = 'Discarding failed: ${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  Future<void> retain(String candidateId) async {
    if (!_begin('Keeping a copy')) {
      return;
    }
    try {
      final ResolutionResult result = await _gateway.retain(candidateId);
      final StoredMedia? media = result.media;
      if (result.status == ResolutionStatus.resolved && media != null) {
        _host = _host!.copyWith(
          retained: <RetainedReference>[
            ..._host!.retained,
            RetainedReference.fromMedia(candidateId, media),
          ],
        );
        await _hostStore.save(_host!);
        _status =
            'Kept a copy outside the package. The full reference '
            '(including owner id) is saved in host storage.';
      } else {
        _error = 'The image could not be kept (${result.status.name}).';
      }
      _applyReport(await _gateway.inspectOutstanding());
      _candidates.removeWhere(
        (CandidateView view) => view.candidate.id == candidateId,
      );
    } on RecoveryStorageException catch (error) {
      _storageError = _describeStorage(error);
    } catch (error) {
      _error = 'Keeping a copy failed: ${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  Future<void> abandonPending(String requestId) async {
    if (!_begin('Abandoning pending request')) {
      return;
    }
    try {
      final ResolutionResult result = await _gateway.abandon(requestId);
      _status =
          'Pending request closed (${result.status.name}). '
          'An outstanding image is not resolved by this.';
      _applyReport(await _gateway.inspectOutstanding());
    } on RecoveryStorageException catch (error) {
      _storageError = _describeStorage(error);
    } catch (error) {
      _error = 'Abandoning failed: ${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  Future<void> readRetained(RetainedReference reference) async {
    if (!_begin('Reading kept copy')) {
      return;
    }
    try {
      final Uint8List bytes = await _gateway.readMedia(reference.toMedia());
      _status = 'Kept copy is readable: ${bytes.length} bytes.';
    } on MediaAccessException {
      _error = 'The kept copy is not readable with the saved reference.';
    } catch (error) {
      _error = 'Reading the kept copy failed: ${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  Future<void> repairFromBackup() async {
    if (!_begin('Repairing from backup')) {
      return;
    }
    try {
      await _gateway.recoverJournalFromBackup();
      _applyReport(await _gateway.inspectOutstanding());
      _status = 'Journal repaired from the backup. Recheck every record.';
    } on RecoveryStorageException catch (error) {
      _storageError = _describeStorage(error);
    } catch (error) {
      _error = 'Repair failed: ${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  Future<void> releaseOwner() => _gateway.close();

  void _applyReport(RecoveryReport report) {
    final Map<String, CandidateView> old = <String, CandidateView>{
      for (final CandidateView view in _candidates) view.candidate.id: view,
    };
    _report = report;
    _candidates = report.outstanding.map((RecoveredCandidate candidate) {
      final CandidateView? previous = old[candidate.id];
      return CandidateView(
        candidate: candidate,
        selectedRequestId: previous?.selectedRequestId,
        preview: previous?.preview,
        previewError: previous?.previewError,
      );
    }).toList();
  }

  CandidateView? _viewFor(String candidateId) {
    for (final CandidateView view in _candidates) {
      if (view.candidate.id == candidateId) {
        return view;
      }
    }
    return null;
  }

  RecoveredCandidate? _findCandidate(RecoveryReport report, String id) {
    for (final RecoveredCandidate candidate in report.outstanding) {
      if (candidate.id == id) {
        return candidate;
      }
    }
    return null;
  }

  CandidateContext? _contextFor(
    RecoveredCandidate candidate,
    String requestId,
  ) {
    for (final CandidateContext context in candidate.candidateContexts) {
      if (context.requestId == requestId) {
        return context;
      }
    }
    return null;
  }

  bool _begin(String label) {
    if (_busy) {
      _status = 'Another action is still running. Wait for it to finish.';
      notifyListeners();
      return false;
    }
    _busy = true;
    _actionLabel = label;
    _error = null;
    notifyListeners();
    return true;
  }

  void _end() {
    _busy = false;
    _actionLabel = null;
    notifyListeners();
  }

  String _describeStorage(RecoveryStorageException error) {
    switch (error.reason) {
      case RecoveryStorageFailure.unsupportedVersion:
        return 'Stored recovery data uses a newer format. Update the app. '
            'Nothing was overwritten.';
      case RecoveryStorageFailure.corrupted:
        return 'Stored recovery data is damaged. It was preserved.';
      case RecoveryStorageFailure.unavailable:
        return 'Private storage is unavailable. Try again.';
    }
  }

  String _describeBlock(RecoveryBlock block) {
    switch (block) {
      case RecoveryBlock.journalDegraded:
        return 'Only the backup journal is trustworthy. Repair from backup '
            'before picking or recovering.';
      case RecoveryBlock.platformUnsupported:
        return 'Lost-pick recovery is only available on Android.';
      case RecoveryBlock.outstandingCandidate:
        return 'An earlier recovered image is still unresolved. '
            'Resolve it before checking again.';
    }
  }
}
