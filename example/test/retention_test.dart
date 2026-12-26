import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:receipt_example/src/app.dart';
import 'package:receipt_example/src/host_store.dart';
import 'package:receipt_example/src/models.dart';
import 'package:receipt_example/src/receipt_controller.dart';

import 'support/fakes.dart';

/// Retention ownership: readable bytes are not a confirmed transfer.
void main() {
  late Directory temporary;
  late Directory hostRoot;
  late HostStore hostStore;
  late FaultyHostStorage faulty;
  late FakeGateway gateway;
  late ReceiptController controller;

  const String owner = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('receipt-retention-');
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

  Future<void> showCandidate() async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[
        recoveredCandidate(media: storedMedia(ownerId: owner)),
      ],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
  }

  Future<ReceiptController> freshController() async {
    final ReceiptController fresh = ReceiptController(
      gateway: gateway,
      hostStore: HostStore(hostRoot),
    );
    await fresh.start();
    return fresh;
  }

  Future<Map<String, Object?>> durableRetained() async {
    final Map<String, Object?> durable = jsonDecode(
      await File('${hostRoot.path}/host_state.json').readAsString(),
    ) as Map<String, Object?>;
    final List<Object?> retained = durable['retained']! as List<Object?>;
    return retained.single! as Map<String, Object?>;
  }

  test('a successful retain confirms the matching reference', () async {
    await showCandidate();
    gateway.retainMedia = storedMedia(ownerId: owner);
    gateway.retainResult = const ResolutionResult(ResolutionStatus.resolved);

    await controller.retain('candidate-1');

    expect(controller.retained.single.confirmed, isTrue);
    expect(controller.status, contains('kept the existing file for this app'));
    expect((await durableRetained())['confirmed'], isTrue);
  });

  test(
    'an interrupted pre-save stays unconfirmed and can be retried',
    () async {
      await showCandidate();
      gateway.retainError = StateError('process died before retain committed');

      await controller.retain('candidate-1');

      expect(controller.retained.single.confirmed, isFalse);
      expect(controller.candidates, hasLength(1));

      final ReceiptController fresh = await freshController();
      await fresh.readRetained(fresh.retained.single);
      expect(fresh.status, contains('does not establish ownership'));
      expect((await durableRetained())['confirmed'], isFalse);

      gateway.retainError = null;
      gateway.retainMedia = storedMedia(ownerId: owner);
      gateway.retainResult = const ResolutionResult(ResolutionStatus.resolved);
      await fresh.retryRetain(fresh.retained.single);

      expect(fresh.retained.single.confirmed, isTrue);
      expect((await durableRetained())['confirmed'], isTrue);
      await fresh.releaseOwner();
    },
  );

  test('a failure after package success but before host confirmation stays '
      'unconfirmed', () async {
    await showCandidate();
    gateway.retainMedia = storedMedia(ownerId: owner);
    gateway.retainResult = const ResolutionResult(ResolutionStatus.resolved);
    // First save records the reference; the confirmation save fails.
    faulty.failOnSaveCall = 2;

    await controller.retain('candidate-1');

    expect(controller.retained.single.confirmed, isFalse);
    expect(controller.error, contains('unconfirmed'));
    expect((await durableRetained())['ownerId'], owner);
    expect((await durableRetained())['confirmed'], isFalse);

    final ReceiptController fresh = await freshController();
    expect(fresh.retained.single.confirmed, isFalse);
    expect(fresh.candidates, isEmpty);
    await fresh.retryRetain(fresh.retained.single);
    expect(fresh.error, contains('no longer outstanding'));
    expect((await durableRetained())['confirmed'], isFalse);
    await fresh.releaseOwner();
  });

  test('an alreadyResolved retain does not confirm', () async {
    await showCandidate();
    gateway.retainResult = const ResolutionResult(
      ResolutionStatus.alreadyResolved,
    );

    await controller.retain('candidate-1');

    expect(controller.retained.single.confirmed, isFalse);
    expect(controller.error, contains('does not confirm retention'));
    expect((await durableRetained())['confirmed'], isFalse);
  });

  test(
    'a later discard does not make an unconfirmed reference valid',
    () async {
      await showCandidate();
      gateway.retainError = StateError('before commit');
      await controller.retain('candidate-1');
      expect(controller.retained.single.confirmed, isFalse);

      await controller.discard('candidate-1');
      expect(controller.candidates, isEmpty);

      await controller.readRetained(controller.retained.single);
      expect(controller.error, contains('not proof of retention'));
      expect((await durableRetained())['confirmed'], isFalse);
    },
  );

  test('removing a reference does not delete the file', () async {
    await showCandidate();
    gateway.retainError = StateError('before commit');
    await controller.retain('candidate-1');
    final RetainedReference reference = controller.retained.single;

    await controller.forgetRetained(reference);

    expect(controller.retained, isEmpty);
    expect(await gateway.readMedia(reference.toMedia()), isNotEmpty);
  });

  testWidgets(
    'an unconfirmed reference offers verify, retry and remove, not confirm',
    (WidgetTester tester) async {
      final MemoryHostStorage memory = MemoryHostStorage()
        ..state = HostState(
          installId: 'host-1',
          activeDraftId: 'draft-lunch',
          attachments: const <AttachmentRecord>[],
          retained: <RetainedReference>[
            RetainedReference(
              candidateId: 'candidate-1',
              relativePath: 'objects/0123456789abcdef0123456789abcdef.media',
              length: 4,
              ownerId: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
              retainedAt: DateTime.now().toUtc(),
              confirmed: false,
            ),
          ],
        );
      final FakeGateway widgetGateway = FakeGateway()
        ..inspectReport = emptyReport(
          outstanding: <RecoveredCandidate>[recoveredCandidate()],
          upstreamEmpty: false,
        )
        ..retainMedia = storedMedia()
        ..retainResult = const ResolutionResult(ResolutionStatus.resolved);
      final ReceiptController widgetController = ReceiptController(
        gateway: widgetGateway,
        hostStore: memory,
      );
      addTearDown(widgetController.releaseOwner);
      await tester.pumpWidget(ReceiptApp(controller: widgetController));
      await tester.pumpAndSettle();

      expect(find.text('Unconfirmed'), findsOneWidget);
      expect(find.text('Confirm reference'), findsNothing);
      expect(find.text('Retry retain'), findsOneWidget);

      final Finder retry = find.byKey(const Key('retry-retained-candidate-1'));
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();

      expect(memory.state.retained.single.confirmed, isTrue);
      expect(find.text('Unconfirmed'), findsNothing);
    },
  );
}
