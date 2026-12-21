import 'dart:typed_data';

import 'package:picker_recovery/picker_recovery.dart';

/// The small part of the public API the example uses.
///
/// A wrapper keeps widget and controller tests deterministic without mocking
/// the plugin internals. The shipped app always uses the real
/// [PickerRecovery].
abstract interface class PickerRecoveryGateway {
  Future<void> initialize();

  Future<PickOutcome> pickImage({
    required PickSource source,
    required PickContext context,
  });

  Future<RecoveryReport> recoverLostData();

  Future<RecoveryReport> inspectOutstanding();

  Future<Uint8List> readMedia(StoredMedia media);

  Future<ResolutionResult> accept(
    String candidateId, {
    required String requestId,
  });

  Future<ResolutionResult> discard(String candidateId);

  Future<ResolutionResult> retain(String candidateId);

  Future<ResolutionResult> abandon(String requestId);

  Future<CleanupReport> cleanup({bool deleteExpiredRequests = false});

  Future<void> recoverJournalFromBackup();

  Future<void> close();
}

/// Production gateway over the one app-wide [PickerRecovery] owner.
final class PluginPickerRecoveryGateway implements PickerRecoveryGateway {
  PluginPickerRecoveryGateway(this._recovery);

  final PickerRecovery _recovery;

  @override
  Future<void> initialize() => _recovery.initialize();

  @override
  Future<PickOutcome> pickImage({
    required PickSource source,
    required PickContext context,
  }) => _recovery.pickImage(source: source, context: context);

  @override
  Future<RecoveryReport> recoverLostData() => _recovery.recoverLostData();

  @override
  Future<RecoveryReport> inspectOutstanding() => _recovery.inspectOutstanding();

  @override
  Future<Uint8List> readMedia(StoredMedia media) => _recovery.readMedia(media);

  @override
  Future<ResolutionResult> accept(
    String candidateId, {
    required String requestId,
  }) => _recovery.accept(candidateId, requestId: requestId);

  @override
  Future<ResolutionResult> discard(String candidateId) =>
      _recovery.discard(candidateId);

  @override
  Future<ResolutionResult> retain(String candidateId) =>
      _recovery.retain(candidateId);

  @override
  Future<ResolutionResult> abandon(String requestId) =>
      _recovery.abandon(requestId);

  @override
  Future<CleanupReport> cleanup({bool deleteExpiredRequests = false}) =>
      _recovery.cleanup(deleteExpiredRequests: deleteExpiredRequests);

  @override
  Future<void> recoverJournalFromBackup() =>
      _recovery.recoverJournalFromBackup();

  @override
  Future<void> close() => _recovery.close();
}
