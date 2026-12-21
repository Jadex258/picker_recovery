import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:receipt_example/src/app.dart';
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
