import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:receipt_example/src/app.dart';
import 'package:receipt_example/src/models.dart';
import 'package:receipt_example/src/receipt_controller.dart';

import 'support/fakes.dart';

void main() {
  late FakeGateway gateway;
  late MemoryHostStorage hostStorage;
  late ReceiptController controller;

  Future<void> tapKey(WidgetTester tester, Key key) async {
    final Finder finder = find.byKey(key);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  setUp(() {
    gateway = FakeGateway();
    hostStorage = MemoryHostStorage();
    controller = ReceiptController(gateway: gateway, hostStore: hostStorage);
  });

  tearDown(() async {
    await controller.releaseOwner();
  });

  testWidgets('startup shows drafts and actions without reading lost data', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(ReceiptApp(controller: controller));
    await tester.pumpAndSettle();
    expect(find.text('Receipt recovery'), findsOneWidget);
    expect(find.byKey(const Key('draft-chip-draft-lunch')), findsOneWidget);
    expect(find.byKey(const Key('draft-chip-draft-taxi')), findsOneWidget);
    expect(find.byKey(const Key('pick-gallery')), findsOneWidget);
    expect(find.byKey(const Key('check-lost')), findsOneWidget);
    expect(gateway.recoverCalls, 0);
  });

  testWidgets('ambiguous candidate lists both contexts and preselects none', (
    WidgetTester tester,
  ) async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[
        recoveredCandidate(
          outcome: CandidateOutcome.ambiguous,
          contexts: <CandidateContext>[
            candidateContext(requestId: 'request-old'),
            candidateContext(requestId: 'request-new'),
          ],
        ),
      ],
      upstreamEmpty: false,
    );
    await tester.pumpWidget(ReceiptApp(controller: controller));
    await tester.pumpAndSettle();
    expect(controller.initialized, isTrue);
    await tapKey(tester, const Key('check-lost'));
    expect(gateway.recoverCalls, 1);
    expect(controller.candidates, hasLength(1));
    expect(find.byType(RadioListTile<String>), findsNWidgets(2));
    expect(find.text('Attach to active draft'), findsOneWidget);
    final RadioGroup<String> group = tester.widget<RadioGroup<String>>(
      find.byType(RadioGroup<String>),
    );
    expect(group.groupValue, isNull);
  });

  testWidgets('explicit confirmation attaches one receipt', (
    WidgetTester tester,
  ) async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[recoveredCandidate()],
      upstreamEmpty: false,
    );
    await tester.pumpWidget(ReceiptApp(controller: controller));
    await tester.pumpAndSettle();
    await tapKey(tester, const Key('check-lost'));
    await tapKey(tester, const Key('context-request-1'));
    await tapKey(tester, const Key('attach-candidate-1'));
    expect(find.text('Attach recovered receipt?'), findsOneWidget);
    await tapKey(tester, const Key('confirm-attach'));
    expect(gateway.acceptCalls, 1);
    expect(controller.host!.attachments, hasLength(1));
  });

  testWidgets('a saved copy from a previous run is reconciled explicitly', (
    WidgetTester tester,
  ) async {
    hostStorage.state = HostState(
      installId: 'host-1',
      activeDraftId: 'draft-lunch',
      attachments: const <AttachmentRecord>[],
      retained: const <RetainedReference>[],
      staged: <StagedAttachment>[
        StagedAttachment(
          id: 'stage-1',
          candidateId: 'candidate-1',
          requestId: 'request-1',
          draftId: 'draft-lunch',
          draftRevision: 3,
          installId: 'host-1',
          relativePath: 'attachments/draft-lunch/stage-1.img',
          length: 4,
          stagedAt: DateTime.now().toUtc(),
        ),
      ],
    );
    hostStorage.files['attachments/draft-lunch/stage-1.img'] =
        Uint8List.fromList(<int>[1, 2, 3, 4]);
    await tester.pumpWidget(ReceiptApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('Saved copies awaiting reconciliation'), findsOneWidget);
    await tapKey(tester, const Key('attach-staged-stage-1'));
    await tapKey(tester, const Key('confirm-attach-staged'));

    expect(hostStorage.state.attachments, hasLength(1));
    expect(hostStorage.state.staged, isEmpty);
  });

  testWidgets('an unconfirmed reference stays unconfirmed after Verify', (
    WidgetTester tester,
  ) async {
    hostStorage.state = HostState(
      installId: 'host-1',
      activeDraftId: 'draft-lunch',
      attachments: const <AttachmentRecord>[],
      retained: <RetainedReference>[
        RetainedReference(
          candidateId: 'candidate-1',
          relativePath: 'objects/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.media',
          length: 4,
          ownerId: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          retainedAt: DateTime.now().toUtc(),
          confirmed: false,
        ),
      ],
    );
    await tester.pumpWidget(ReceiptApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('Unconfirmed'), findsOneWidget);
    await tapKey(tester, const Key('verify-retained-candidate-1'));

    expect(hostStorage.state.retained.single.confirmed, isFalse);
    expect(find.text('Unconfirmed'), findsOneWidget);
  });

  testWidgets('a mediaUnavailable retain keeps the candidate and discard', (
    WidgetTester tester,
  ) async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[recoveredCandidate()],
      upstreamEmpty: false,
    );
    gateway.retainResult = const ResolutionResult(
      ResolutionStatus.mediaUnavailable,
    );
    await tester.pumpWidget(ReceiptApp(controller: controller));
    await tester.pumpAndSettle();
    await tapKey(tester, const Key('check-lost'));

    await tapKey(tester, const Key('retain-candidate-1'));

    expect(find.byKey(const Key('candidate-candidate-1')), findsOneWidget);
    expect(find.byKey(const Key('discard-candidate-1')), findsOneWidget);
  });

  testWidgets('narrow screen with large text does not overflow', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(ReceiptApp(controller: controller));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('pick-gallery')), findsOneWidget);
    expect(find.byKey(const Key('draft-chip-draft-lunch')), findsOneWidget);
  });
}
