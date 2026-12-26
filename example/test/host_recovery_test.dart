import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:receipt_example/src/host_store.dart';
import 'package:receipt_example/src/models.dart';
import 'package:receipt_example/src/receipt_controller.dart';

import 'support/fakes.dart';

/// Regressions for host-side durability around destructive resolutions.
///
/// Every test uses the real file-backed [HostStore] in a temporary directory
/// and injects failures at the host index write, never inside plugin code.
void main() {
  late Directory temporary;
  late Directory hostRoot;
  late HostStore hostStore;
  late FaultyHostStorage faulty;
  late FakeGateway gateway;
  late ReceiptController controller;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('receipt-host-test-');
    hostRoot = Directory('${temporary.path}/host');
    hostStore = HostStore(hostRoot, installId: 'host-1');
    await hostStore.load();
    faulty = FaultyHostStorage(hostStore);
    gateway = FakeGateway();
    controller = ReceiptController(gateway: gateway, hostStore: faulty);
  });

  tearDown(() async {
    await controller.releaseOwner();
    await temporary.delete(recursive: true);
  });

  Future<List<File>> attachmentFiles() async {
    final Directory directory = Directory('${hostRoot.path}/attachments');
    if (!await directory.exists()) {
      return <File>[];
    }
    return directory
        .list(recursive: true)
        .where((FileSystemEntity entity) => entity is File)
        .cast<File>()
        .toList();
  }

  Future<void> showCandidate({StoredMedia? media}) async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[recoveredCandidate(media: media)],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    final CandidateView view = controller.candidates.single;
    controller.selectContext(
      view.candidate.id,
      view.candidate.candidateContexts.single.requestId,
    );
  }

  Future<ReceiptController> freshController({FakeGateway? withGateway}) async {
    final FakeGateway freshGateway =
        withGateway ?? (FakeGateway()..inspectReport = gateway.inspectReport);
    final ReceiptController fresh = ReceiptController(
      gateway: freshGateway,
      hostStore: HostStore(hostRoot),
    );
    await fresh.start();
    return fresh;
  }

  test(
    'a failed host receipt save never calls accept and keeps both copies',
    () async {
      await showCandidate();
      faulty.failOnSaveCall = 1;

      await controller.confirmAttach('candidate-1');

      expect(gateway.acceptCalls, 0);
      expect(gateway.mediaConsumed, isFalse);
      expect(controller.host!.attachments, isEmpty);
      expect(await attachmentFiles(), isEmpty);
      final ReceiptController fresh = await freshController();
      expect(fresh.candidates, hasLength(1));
      await fresh.releaseOwner();
    },
  );

  test('a host index failure after accept keeps the only saved copy', () async {
    await showCandidate();
    // First save stages the receipt; the second finalizes the index.
    faulty.failOnSaveCall = 2;

    await controller.confirmAttach('candidate-1');

    expect(gateway.acceptCalls, 1);
    expect(gateway.mediaConsumed, isTrue);
    expect(controller.host!.attachments, isEmpty);
    expect(await attachmentFiles(), isNotEmpty);
    expect(controller.error, isNot(contains('still unresolved')));
  });

  test('an uncertain accept keeps the saved copy', () async {
    await showCandidate();
    gateway.acceptError = StateError('injected accept failure');
    gateway.acceptCommitsBeforeError = true;

    await controller.confirmAttach('candidate-1');

    expect(gateway.mediaConsumed, isTrue);
    expect(await attachmentFiles(), isNotEmpty);
    expect(controller.error, isNot(contains('still unresolved')));
  });

  test('a mediaUnavailable retain keeps the candidate visible', () async {
    await showCandidate();
    gateway.retainResult = const ResolutionResult(
      ResolutionStatus.mediaUnavailable,
    );

    await controller.retain('candidate-1');

    expect(gateway.retainCalls, 1);
    expect(controller.candidates, hasLength(1));
    expect(controller.retained, isEmpty);
    expect(controller.error, contains('still'));
  });

  test('a retain save failure preserves the full reference', () async {
    await showCandidate(
      media: storedMedia(ownerId: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'),
    );
    gateway.retainMedia = storedMedia(
      ownerId: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    );
    gateway.retainResult = const ResolutionResult(ResolutionStatus.resolved);
    // First save records the reference; the confirmation save fails.
    faulty.failOnSaveCall = 2;

    await controller.retain('candidate-1');

    final Map<String, Object?> durable = jsonDecode(
      await File('${hostRoot.path}/host_state.json').readAsString(),
    ) as Map<String, Object?>;
    final List<Object?> retained = durable['retained']! as List<Object?>;
    expect(retained, hasLength(1));
    expect(
      (retained.single! as Map<String, Object?>)['ownerId'],
      'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    );
    expect((retained.single! as Map<String, Object?>)['confirmed'], isFalse);
    expect(controller.status ?? '', isNot(contains('outside the package')));
  });

  test('a failed draft switch keeps the last committed draft', () async {
    await controller.start();
    faulty.failOnSaveCall = 1;

    await controller.selectDraft('draft-taxi');

    expect(controller.activeDraft.id, 'draft-lunch');
    expect((await HostStore(hostRoot).load()).activeDraftId, 'draft-lunch');
  });

  test(
    'a failed ephemeral save keeps the preview and does not duplicate',
    () async {
      final File source = File('${temporary.path}/ephemeral.png');
      await source.writeAsBytes(<int>[1, 2, 3, 4]);
      gateway.pickOutcome = PickCompleted(path: source.path);
      await controller.start();
      await controller.pick(PickSource.gallery);
      expect(controller.ephemeralPath, isNotNull);
      faulty.failOnSaveCall = 1;

      await controller.saveEphemeralToDraft();

      expect(controller.host!.attachments, isEmpty);
      expect(controller.ephemeralPath, isNotNull);
      expect(controller.ephemeralPreview, isNotNull);

      await controller.saveEphemeralToDraft();

      expect(controller.host!.attachments, hasLength(1));
      expect(await attachmentFiles(), hasLength(1));
    },
  );

  test(
    'alreadyResolved does not attach the saved copy automatically',
    () async {
      await showCandidate();
      gateway.acceptResult = const ResolutionResult(
        ResolutionStatus.alreadyResolved,
      );

      await controller.confirmAttach('candidate-1');

      expect(controller.host!.attachments, isEmpty);
      expect(controller.status ?? '', isNot(contains('already acknowledged')));
      expect(controller.error, contains('does not prove'));
    },
  );

  test(
    'a restart between the host record and accept retries the same copy',
    () async {
      await showCandidate();
      gateway.acceptError = StateError('process died before accept');
      await controller.confirmAttach('candidate-1');
      expect(gateway.acceptCalls, 1);
      expect(gateway.mediaConsumed, isFalse);
      expect(await attachmentFiles(), hasLength(1));

      final FakeGateway retryGateway = FakeGateway()
        ..inspectReport = gateway.inspectReport;
      final ReceiptController fresh = await freshController(
        withGateway: retryGateway,
      );
      expect(fresh.staged, hasLength(1));
      expect(fresh.candidates, hasLength(1));
      final StagedAttachment stage = fresh.staged.single;
      fresh.selectContext(stage.candidateId, stage.requestId);
      await fresh.confirmAttach(stage.candidateId);

      expect(retryGateway.acceptCalls, 1);
      expect(fresh.host!.attachments, hasLength(1));
      expect(fresh.staged, isEmpty);
      expect(await attachmentFiles(), hasLength(1));
      await fresh.releaseOwner();
    },
  );

  test(
    'a restart after a failed host finalization adds the saved copy once',
    () async {
      await showCandidate();
      faulty.failOnSaveCall = 2;
      await controller.confirmAttach('candidate-1');
      expect(gateway.acceptCalls, 1);
      expect(controller.host!.attachments, isEmpty);
      expect(await attachmentFiles(), hasLength(1));

      final FakeGateway reconcileGateway = FakeGateway()
        ..inspectReport = gateway.inspectReport;
      final ReceiptController fresh = await freshController(
        withGateway: reconcileGateway,
      );
      expect(fresh.staged, hasLength(1));
      expect(fresh.host!.attachments, isEmpty);
      await fresh.attachStaged(fresh.staged.single.id);

      expect(reconcileGateway.acceptCalls, 0);
      expect(fresh.host!.attachments, hasLength(1));
      expect(fresh.staged, isEmpty);
      expect(await attachmentFiles(), hasLength(1));
      await fresh.releaseOwner();
    },
  );

  test('an uncertain accept is kept and shown after restart', () async {
    await showCandidate();
    gateway.acceptError = StateError('after commit');
    gateway.acceptCommitsBeforeError = true;

    await controller.confirmAttach('candidate-1');

    expect(controller.error, contains('may or may not'));
    final ReceiptController fresh = await freshController();
    expect(fresh.staged, hasLength(1));
    expect(fresh.candidates, isEmpty);
    expect(await attachmentFiles(), hasLength(1));
    await fresh.releaseOwner();
  });

  test(
    'a mediaCleanupFailed accept keeps the host receipt and stays responsive',
    () async {
      await showCandidate();
      gateway.acceptResult = const ResolutionResult(
        ResolutionStatus.mediaCleanupFailed,
      );

      await controller.confirmAttach('candidate-1');

      expect(controller.busy, isFalse);
      expect(controller.host!.attachments, hasLength(1));
      expect(controller.staged, isEmpty);
      // Message reflects withheld/refused deletion possibility.
      expect(
        controller.status,
        contains('safe package media deletion could not be established'),
      );
      expect(await attachmentFiles(), hasLength(1));
    },
  );

  test('notFound keeps the saved copy instead of deleting it', () async {
    await showCandidate();
    gateway.acceptResult = const ResolutionResult(ResolutionStatus.notFound);

    await controller.confirmAttach('candidate-1');

    expect(controller.host!.attachments, isEmpty);
    expect(controller.staged, hasLength(1));
    expect(controller.error, contains('no longer knows'));
    expect(await attachmentFiles(), hasLength(1));
  });

  test('draft selection is serialized with other actions', () async {
    await controller.start();
    faulty.saveGate = Completer<void>();
    final Future<void> switching = controller.selectDraft('draft-taxi');
    await Future<void>.delayed(Duration.zero);

    await controller.selectDraft('draft-lunch');

    expect(controller.status, contains('Another action'));
    faulty.saveGate!.complete();
    await switching;
    expect(controller.activeDraft.id, 'draft-taxi');
  });

  test(
    'a successful retain keeps the pending request and explains ownership',
    () async {
      gateway.inspectReport = emptyReport(
        outstanding: <RecoveredCandidate>[recoveredCandidate()],
        pendingPicks: <PendingPick>[pendingPick()],
        upstreamEmpty: false,
      );
      gateway.retainMedia = storedMedia();
      gateway.retainResult = const ResolutionResult(ResolutionStatus.resolved);
      await controller.start();
      await controller.checkForLostData();

      await controller.retain('candidate-1');

      expect(controller.pendingPicks, hasLength(1));
      expect(
        controller.status,
        contains('kept the existing file for this app'),
      );
      expect(controller.status ?? '', isNot(contains('outside the package')));
      expect(controller.retained.single.confirmed, isTrue);
    },
  );
}
