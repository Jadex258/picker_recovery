import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:receipt_example/src/app.dart';
import 'package:receipt_example/src/host_store.dart';
import 'package:receipt_example/src/models.dart';
import 'package:receipt_example/src/receipt_controller.dart';

import 'support/fakes.dart';

/// Widget regressions for retention feedback and ownership labels.
void main() {
  Future<MemoryHostStorage> pumpRetention(
    WidgetTester tester, {
    ResolutionResult retainResult = const ResolutionResult(
      ResolutionStatus.resolved,
    ),
    Object? retainError,
    bool retainCommitsBeforeError = false,
    int? failOnSaveCall,
    bool withRetained = true,
  }) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final MemoryHostStorage memory = MemoryHostStorage()
      ..state = HostState(
        installId: 'host-1',
        activeDraftId: 'draft-lunch',
        attachments: const <AttachmentRecord>[],
        retained: withRetained
            ? <RetainedReference>[
                RetainedReference(
                  candidateId: 'candidate-1',
                  relativePath:
                      'objects/0123456789abcdef0123456789abcdef.media',
                  length: 4,
                  ownerId: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                  retainedAt: DateTime.now().toUtc(),
                  confirmed: false,
                ),
              ]
            : const <RetainedReference>[],
      );
    final HostStorage store = failOnSaveCall == null
        ? memory
        : (FaultyHostStorage(memory)..failOnSaveCall = failOnSaveCall);
    final FakeGateway gateway = FakeGateway()
      ..inspectReport = emptyReport(
        outstanding: <RecoveredCandidate>[recoveredCandidate()],
        upstreamEmpty: false,
      )
      ..retainMedia = storedMedia()
      ..retainResult = retainResult
      ..retainError = retainError
      ..retainCommitsBeforeError = retainCommitsBeforeError;
    final ReceiptController controller = ReceiptController(
      gateway: gateway,
      hostStore: store,
    );
    addTearDown(controller.releaseOwner);
    await tester.pumpWidget(ReceiptApp(controller: controller));
    await tester.pumpAndSettle();
    return memory;
  }

  Future<void> tapRetry(WidgetTester tester) async {
    final Finder retry = find.byKey(const Key('retry-retained-candidate-1'));
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'feedback is visible at the action in a small scrolled viewport',
    (WidgetTester tester) async {
      await pumpRetention(tester);

      await tapRetry(tester);

      final Finder feedback = find.byKey(
        const Key('retention-action-feedback'),
      );
      expect(feedback, findsOneWidget);
      final Rect rect = tester.getRect(feedback);
      final Size viewport =
          tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(viewport.height));
      expect(
        find.textContaining('kept the existing file for this app'),
        findsWidgets,
      );
    },
  );

  testWidgets('initial retain feedback is visible at the action', (
    WidgetTester tester,
  ) async {
    await pumpRetention(tester, withRetained: false);

    final Finder retain = find.byKey(const Key('retain-candidate-1'));
    await tester.ensureVisible(retain);
    await tester.pumpAndSettle();
    await tester.tap(retain);
    await tester.pumpAndSettle();

    final Finder feedback = find.byKey(const Key('retention-action-feedback'));
    expect(feedback, findsOneWidget);
    final Rect rect = tester.getRect(feedback);
    final Size viewport =
        tester.view.physicalSize / tester.view.devicePixelRatio;
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(viewport.height));
  });

  testWidgets('a failed retain keeps the reference unconfirmed and shows it', (
    WidgetTester tester,
  ) async {
    await pumpRetention(
      tester,
      retainResult: const ResolutionResult(ResolutionStatus.mediaUnavailable),
    );

    await tapRetry(tester);

    expect(
      find.descendant(
        of: find.byKey(const Key('retention-action-feedback')),
        matching: find.textContaining('No complete readable copy'),
      ),
      findsOneWidget,
    );
    // No transfer happened, so no reference is kept and nothing is confirmed.
    expect(find.text('Confirmed'), findsNothing);
    expect(find.byKey(const Key('candidate-candidate-1')), findsOneWidget);
  });

  testWidgets('alreadyResolved never confirms retention', (
    WidgetTester tester,
  ) async {
    await pumpRetention(
      tester,
      retainResult: const ResolutionResult(ResolutionStatus.alreadyResolved),
    );

    await tapRetry(tester);

    expect(
      find.descendant(
        of: find.byKey(const Key('retention-action-feedback')),
        matching: find.textContaining('does not confirm retention'),
      ),
      findsOneWidget,
    );
    expect(find.text('Unconfirmed'), findsOneWidget);
  });

  testWidgets('a failed confirmation write is not shown as confirmed', (
    WidgetTester tester,
  ) async {
    final MemoryHostStorage memory = await pumpRetention(
      tester,
      failOnSaveCall: 1,
    );

    await tapRetry(tester);

    expect(
      find.descendant(
        of: find.byKey(const Key('retention-action-feedback')),
        matching: find.textContaining('could not'),
      ),
      findsOneWidget,
    );
    expect(find.text('Unconfirmed'), findsOneWidget);
    expect(memory.state.retained.single.confirmed, isFalse);
  });

  testWidgets('switching drafts clears the action feedback', (
    WidgetTester tester,
  ) async {
    await pumpRetention(tester);
    await tapRetry(tester);
    expect(find.byKey(const Key('retention-action-feedback')), findsOneWidget);

    final Finder taxi = find.byKey(const Key('draft-chip-draft-taxi'));
    await tester.ensureVisible(taxi);
    await tester.pumpAndSettle();
    await tester.tap(taxi);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('retention-action-feedback')), findsNothing);
  });
}
