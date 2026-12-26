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

  /// Saved recovered copies that are not attached yet.
  List<StagedAttachment> get staged =>
      _host?.staged ?? const <StagedAttachment>[];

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
    if (_busy) {
      _status = 'Another action is still running. Wait for it to finish.';
      notifyListeners();
      return;
    }
    if (_host == null || draftId == _host!.activeDraftId) {
      return;
    }
    final ExpenseDraft? draft = ExpenseDraft.byId(draftId);
    if (draft == null) {
      return;
    }
    if (!_begin('Switching draft')) {
      return;
    }
    try {
      final HostState next = _host!.copyWith(activeDraftId: draftId);
      await _hostStore.save(next);
      _host = next;
      _status = 'Active draft is now ${draft.title}.';
    } catch (error) {
      _error =
          'The active draft could not be changed: ${error.runtimeType}. '
          'The last saved draft is still active.';
    } finally {
      _end();
    }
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
      final HostState next = _host!.copyWith(
        attachments: <AttachmentRecord>[..._host!.attachments, record],
      );
      try {
        await _hostStore.save(next);
        _host = next;
      } catch (_) {
        // The write may have committed. Reload before deleting anything.
        final HostState? durable = await _reloadHost();
        final bool committed =
            durable?.attachments.any(
              (AttachmentRecord entry) => entry.id == record.id,
            ) ??
            false;
        if (!committed) {
          await _hostStore.deleteAttachment(record);
          rethrow;
        }
      }
      _ephemeralPath = null;
      _ephemeralPreview = null;
      _pickOutcome = null;
      _status = 'Receipt saved to ${draft.title}.';
    } catch (error) {
      _error =
          'The receipt could not be saved: ${error.runtimeType}. '
          'The picker copy is still shown and can be saved again.';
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
  ///
  /// The receipt bytes and a durable host record are saved first. `accept` is
  /// only called after both writes succeeded. Once it may have committed, the
  /// saved copy is never removed automatically.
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
    bool acceptAttempted = false;
    try {
      // Recheck everything at confirmation time.
      final RecoveryReport fresh = await _gateway.inspectOutstanding();
      final RecoveredCandidate? candidate = _findCandidate(fresh, candidateId);
      if (candidate == null) {
        _applyReport(fresh);
        _error =
            'That recovered image is no longer outstanding. '
            'Nothing was attached.'
            '${_stagedFor(candidateId) == null ? '' : ' A saved copy is still listed below for reconciliation.'}';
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

      StagedAttachment? staged = _stagedFor(candidateId);
      if (staged != null) {
        if (staged.requestId != requestId ||
            staged.draftId != draft.id ||
            staged.installId != host.installId) {
          _error =
              'A saved copy from an earlier attempt belongs to a different '
              'request or draft. Review the saved copy below before retrying.';
          return;
        }
        final Uint8List? savedBytes = await _hostStore.readAttachment(
          staged.toAttachment(),
        );
        if (savedBytes == null || savedBytes.length != staged.length) {
          _error =
              'The saved copy is missing or incomplete. '
              'Delete it below and try again.';
          return;
        }
      } else {
        final Uint8List bytes = await _gateway.readMedia(candidate.media!);
        final AttachmentRecord record = await _hostStore.saveAttachment(
          draftId: draft.id,
          bytes: bytes,
          source: 'recovered',
          candidateId: candidateId,
          requestId: requestId,
        );
        final StagedAttachment recordToStage = StagedAttachment.fromRecord(
          record,
          candidateId: candidateId,
          requestId: requestId,
          draftRevision: draft.revision,
          installId: host.installId,
          stagedAt: _clock().toUtc(),
        );
        final HostState next = host.copyWith(
          staged: <StagedAttachment>[...host.staged, recordToStage],
        );
        try {
          await _hostStore.save(next);
          _host = next;
          staged = recordToStage;
        } catch (_) {
          // The host write may have committed. Reload before deleting.
          final HostState? durable = await _reloadHost();
          final bool committed =
              durable?.staged.any(
                (StagedAttachment entry) => entry.id == recordToStage.id,
              ) ??
              false;
          if (!committed) {
            await _hostStore.deleteAttachment(record);
            rethrow;
          }
          staged = recordToStage;
        }
      }

      // Both the bytes and their metadata are durable now. The package may
      // attempt deletion only when it can prove the copy is disposable. The host
      // copy is never deleted automatically.
      final StagedAttachment durableStage = staged;
      acceptAttempted = true;
      final ResolutionResult resolution;
      try {
        resolution = await _gateway.accept(candidateId, requestId: requestId);
      } catch (error) {
        _error =
            'The package call failed after the receipt was saved. '
            'It may or may not have accepted the image. The saved copy was '
            'kept. Recheck and reconcile it below (${error.runtimeType}).';
        await _refreshReportQuietly();
        return;
      }
      switch (resolution.status) {
        case ResolutionStatus.resolved:
        case ResolutionStatus.mediaCleanupFailed:
          await _finalizeStage(durableStage, resolution.status, draft);
        case ResolutionStatus.alreadyResolved:
          _error =
              'The package reports this image as already resolved. '
              'That does not prove it was accepted for ${draft.title} or the '
              'chosen request. The saved copy is kept below; review it before '
              'attaching.';
        case ResolutionStatus.mediaUnavailable:
          _error =
              'The package could not confirm a readable copy, so nothing was '
              'accepted. The saved copy is kept below for a deliberate retry '
              'or deletion.';
        case ResolutionStatus.notFound:
          _error =
              'The package no longer knows this image, so nothing was '
              'accepted. The saved copy is kept below for reconciliation.';
      }
      await _refreshReportQuietly();
    } on MediaAccessException {
      _error = 'The recovered file is not readable. Nothing was attached.';
    } on RecoveryStorageException catch (error) {
      _storageError = _describeStorage(error);
    } catch (error) {
      _error =
          'Attaching failed: ${error.runtimeType}. '
          '${acceptAttempted ? 'The saved copy was kept for reconciliation.' : 'The recovered image is still unresolved.'}';
    } finally {
      _end();
    }
  }

  /// Completes a staged copy after the package already accepted the image.
  Future<void> _finalizeStage(
    StagedAttachment stage,
    ResolutionStatus status,
    ExpenseDraft draft,
  ) async {
    final HostState host = _host!;
    final HostState next = host.copyWith(
      attachments: <AttachmentRecord>[
        ...host.attachments,
        stage.toAttachment(),
      ],
      staged: host.staged
          .where((StagedAttachment entry) => entry.id != stage.id)
          .toList(),
    );
    try {
      await _hostStore.save(next);
      _host = next;
      _status = status == ResolutionStatus.mediaCleanupFailed
          ? 'Receipt attached to ${draft.title}. The decision was saved, but '
                'safe package media deletion could not be established. The '
                'package copy may remain; keep the saved copy and run cleanup '
                'later if needed.'
          : 'Receipt attached to ${draft.title}.';
    } catch (_) {
      final HostState? durable = await _reloadHost();
      final bool committed =
          durable?.attachments.any(
            (AttachmentRecord record) => record.id == stage.id,
          ) ??
          false;
      if (committed) {
        _status = 'Receipt attached to ${draft.title}.';
        return;
      }
      _error =
          'The image was accepted, but the receipt could not be added to the '
          'host index. The saved copy is still at ${stage.relativePath}. '
          'Add or delete it in the saved copies section.';
    }
  }

  Future<void> discard(String candidateId) async {
    if (!_begin('Discarding image')) {
      return;
    }
    try {
      final ResolutionResult result = await _gateway.discard(candidateId);
      _status = 'Discarded (${result.status.name}).';
      // The report is authoritative; an unsuccessful discard stays visible.
      await _refreshReportQuietly();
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
      final CandidateView? view = _viewFor(candidateId);
      final RecoveredCandidate? candidate = view?.candidate;
      final StoredMedia? media = candidate?.media;
      if (candidate == null ||
          media == null ||
          candidate.copyState != CopyState.complete) {
        _error = 'No complete copy is available to retain.';
        return;
      }

      // Save the full reference before retain can resolve the candidate. If
      // the confirmation write fails, this unconfirmed record still holds the
      // path, length and owner id needed to read the file after a restart.
      RetainedReference? pending;
      for (final RetainedReference entry in _host!.retained) {
        if (entry.candidateId == candidateId && !entry.confirmed) {
          pending = entry;
        }
      }
      if (pending != null && !_matchesReference(media, pending)) {
        _error =
            'A saved unconfirmed reference does not match the current image. '
            'Verify or remove it before retaining again.';
        return;
      }
      if (pending == null) {
        final RetainedReference created = RetainedReference.fromMedia(
          candidateId,
          media,
          confirmed: false,
          retainedAt: _clock().toUtc(),
        );
        final HostState next = _host!.copyWith(
          retained: <RetainedReference>[..._host!.retained, created],
        );
        try {
          await _hostStore.save(next);
          _host = next;
        } catch (_) {
          final HostState? durable = await _reloadHost();
          final bool committed =
              durable?.retained.any(
                (RetainedReference entry) =>
                    entry.candidateId == candidateId && !entry.confirmed,
              ) ??
              false;
          if (!committed) {
            rethrow;
          }
        }
        pending = created;
      }

      final ResolutionResult result = await _gateway.retain(candidateId);
      final StoredMedia? kept = result.media;
      if (result.status == ResolutionStatus.resolved && kept != null) {
        final bool matches = _matchesReference(kept, pending);
        if (!matches) {
          _error =
              'The package returned a different reference than the one '
              'saved. The saved reference stays unconfirmed; verify or '
              'remove it.';
        } else {
          final HostState current = _host!;
          final HostState next = current.copyWith(
            retained: <RetainedReference>[
              for (final RetainedReference entry in current.retained)
                entry.sameAs(pending) ? entry.copyWith(confirmed: true) : entry,
            ],
          );
          try {
            await _hostStore.save(next);
            _host = next;
            _status =
                'The package kept the existing file for this app. '
                'It stays where it is and package cleanup will not delete it. '
                'The reference is confirmed in host storage for this witnessed retain.';
          } catch (_) {
            await _reloadHost();
            _error =
                'The retain call succeeded, but the host could not '
                'store the confirmation. The reference remains unconfirmed '
                'with path ${pending.relativePath} and owner ${pending.ownerId}. '
                'Readable bytes alone will not confirm it.';
          }
        }
      } else if (result.status == ResolutionStatus.mediaUnavailable) {
        // No transfer was made, so withdraw the unconfirmed reference and leave
        // the candidate visible.
        final HostState current = _host!;
        final HostState next = current.copyWith(
          retained: current.retained
              .where(
                (RetainedReference entry) =>
                    !(entry.sameAs(pending!) && !entry.confirmed),
              )
              .toList(),
        );
        try {
          await _hostStore.save(next);
          _host = next;
        } catch (_) {
          await _reloadHost();
        }
        _error =
            'No complete readable copy was available, so the package made no '
            'retain handoff. The image is still outstanding and can be discarded.';
      } else if (result.status == ResolutionStatus.alreadyResolved) {
        _error =
            'The package reports this image as already resolved. '
            'That does not confirm retention. The saved reference stays '
            'unconfirmed; verify or remove it.';
      } else {
        _error =
            'The package no longer knows this image. '
            'The saved reference stays unconfirmed; verify or remove it.';
      }
      await _refreshReportQuietly();
    } on RecoveryStorageException catch (error) {
      _storageError = _describeStorage(error);
    } catch (error) {
      _error =
          'Keeping a copy failed: ${error.runtimeType}. '
          'No keep is treated as confirmed.';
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

  /// Non-destructive check that the saved reference can read the file.
  ///
  /// Readability never confirms ownership. Repair can replay an already
  /// retained file, and current status, readability or `alreadyResolved` do not
  /// prove which earlier decision occurred. Only a witnessed successful retain
  /// for the exact same reference confirms the handoff.
  Future<void> readRetained(RetainedReference reference) async {
    if (!_begin('Reading saved reference')) {
      return;
    }
    try {
      final Uint8List bytes = await _gateway.readMedia(reference.toMedia());
      _status =
          'The saved bytes are readable: ${bytes.length} bytes. '
          'Readability does not establish ownership; only a witnessed '
          'successful retain does.';
    } on MediaAccessException {
      _error =
          'The saved reference cannot read the file. '
          'It is not proof of retention.';
    } catch (error) {
      _error = 'Reading the saved reference failed: ${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  /// Explicit retry of retain for an unconfirmed reference whose candidate is
  /// still outstanding and whose media still matches.
  Future<void> retryRetain(RetainedReference reference) async {
    if (_busy) {
      _status = 'Another action is still running. Wait for it to finish.';
      notifyListeners();
      return;
    }
    final CandidateView? view = _viewFor(reference.candidateId);
    if (view == null) {
      _error =
          'That recovered image is no longer outstanding. '
          'Retention cannot be confirmed by a retry. Verify or remove the '
          'reference.';
      notifyListeners();
      return;
    }
    final StoredMedia? media = view.candidate.media;
    if (media == null || !_matchesReference(media, reference)) {
      _error =
          'The outstanding image no longer matches the saved reference. '
          'Verify or remove the reference.';
      notifyListeners();
      return;
    }
    await retain(reference.candidateId);
  }

  /// Retries the attach for a saved copy whose candidate is still outstanding.
  Future<void> retryStaged(String stageId) async {
    if (_busy) {
      _status = 'Another action is still running. Wait for it to finish.';
      notifyListeners();
      return;
    }
    final StagedAttachment? stage = _stageById(stageId);
    if (stage == null) {
      _error = 'That saved copy no longer exists.';
      notifyListeners();
      return;
    }
    final CandidateView? view = _viewFor(stage.candidateId);
    if (view == null) {
      _error =
          'That recovered image is no longer outstanding. '
          'Add the saved copy to a draft or delete it.';
      notifyListeners();
      return;
    }
    final bool hasContext = view.candidate.candidateContexts.any(
      (CandidateContext context) => context.requestId == stage.requestId,
    );
    if (!hasContext) {
      _error =
          'The request chosen earlier no longer belongs to this image. '
          'Review the contexts and choose again, or delete the saved copy.';
      notifyListeners();
      return;
    }
    view.selectedRequestId = stage.requestId;
    await confirmAttach(stage.candidateId);
  }

  /// Adds a saved copy to its draft after the package already resolved it.
  Future<void> attachStaged(String stageId) async {
    if (!_begin('Adding saved receipt')) {
      return;
    }
    try {
      final StagedAttachment? stage = _stageById(stageId);
      if (stage == null) {
        _error = 'That saved copy no longer exists.';
        return;
      }
      final HostState host = _host!;
      if (stage.installId != host.installId) {
        _error = 'The saved copy belongs to a different app installation.';
        return;
      }
      final ExpenseDraft? draft = ExpenseDraft.byId(stage.draftId);
      if (draft == null) {
        _error = 'The saved copy belongs to an unknown draft.';
        return;
      }
      if (host.attachments.any(
        (AttachmentRecord record) => record.candidateId == stage.candidateId,
      )) {
        _error =
            'A receipt for this image is already attached. '
            'Delete the duplicate saved copy instead.';
        return;
      }
      final Uint8List? bytes = await _hostStore.readAttachment(
        stage.toAttachment(),
      );
      if (bytes == null || bytes.length != stage.length) {
        _error = 'The saved copy is missing or incomplete. Delete it instead.';
        return;
      }
      final HostState next = host.copyWith(
        attachments: <AttachmentRecord>[
          ...host.attachments,
          stage.toAttachment(),
        ],
        staged: host.staged
            .where((StagedAttachment entry) => entry.id != stageId)
            .toList(),
      );
      try {
        await _hostStore.save(next);
        _host = next;
        _status = 'Saved receipt attached to ${draft.title}.';
      } catch (_) {
        final HostState? durable = await _reloadHost();
        final bool committed =
            durable?.attachments.any(
              (AttachmentRecord record) => record.id == stageId,
            ) ??
            false;
        if (committed) {
          _status = 'Saved receipt attached to ${draft.title}.';
        } else {
          _error =
              'The saved receipt could not be added to the host index. '
              'It remains listed below.';
        }
      }
    } catch (error) {
      _error = 'Adding the saved receipt failed: ${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  /// Deletes a saved copy explicitly. This is the only path that removes it.
  Future<void> deleteStaged(String stageId) async {
    if (!_begin('Deleting saved copy')) {
      return;
    }
    try {
      final StagedAttachment? stage = _stageById(stageId);
      if (stage == null) {
        _error = 'That saved copy no longer exists.';
        return;
      }
      await _hostStore.deleteAttachment(stage.toAttachment());
      final HostState next = _host!.copyWith(
        staged: _host!.staged
            .where((StagedAttachment entry) => entry.id != stageId)
            .toList(),
      );
      try {
        await _hostStore.save(next);
        _host = next;
        _status = 'Saved copy deleted.';
      } catch (_) {
        await _reloadHost();
        _error =
            'The file was deleted, but the host index could not be updated. '
            'The saved copy may still be listed until you delete it again.';
      }
    } catch (error) {
      _error = 'Deleting the saved copy failed: ${error.runtimeType}.';
    } finally {
      _end();
    }
  }

  /// Removes a retained reference from the host index. The file is never
  /// deleted here, even when the reference is unconfirmed.
  Future<void> forgetRetained(RetainedReference reference) async {
    if (!_begin('Removing saved reference')) {
      return;
    }
    try {
      final HostState current = _host!;
      final HostState next = current.copyWith(
        retained: current.retained
            .where((RetainedReference entry) => !entry.sameAs(reference))
            .toList(),
      );
      await _hostStore.save(next);
      _host = next;
      _status =
          'Reference removed from host storage. The file was not deleted.';
    } catch (error) {
      _error = 'Removing the reference failed: ${error.runtimeType}.';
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

  bool _matchesReference(StoredMedia media, RetainedReference reference) =>
      media.relativePath == reference.relativePath &&
      media.length == reference.length &&
      media.ownerId == reference.ownerId;

  StagedAttachment? _stagedFor(String candidateId) {
    for (final StagedAttachment staged
        in _host?.staged ?? const <StagedAttachment>[]) {
      if (staged.candidateId == candidateId) {
        return staged;
      }
    }
    return null;
  }

  StagedAttachment? _stageById(String stageId) {
    for (final StagedAttachment staged
        in _host?.staged ?? const <StagedAttachment>[]) {
      if (staged.id == stageId) {
        return staged;
      }
    }
    return null;
  }

  /// Reloads the durable host state after an uncertain write.
  Future<HostState?> _reloadHost() async {
    try {
      final HostState loaded = await _hostStore.load();
      _host = loaded;
      return loaded;
    } catch (_) {
      return null;
    }
  }

  Future<RecoveryReport?> _refreshReportQuietly() async {
    try {
      final RecoveryReport report = await _gateway.inspectOutstanding();
      _applyReport(report);
      return report;
    } catch (_) {
      return null;
    }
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
