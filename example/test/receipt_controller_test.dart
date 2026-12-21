import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:receipt_example/src/host_store.dart';
import 'package:receipt_example/src/receipt_controller.dart';

import 'support/fakes.dart';

void main() {
  late Directory temporary;
  late HostStore hostStore;
  late FakeGateway gateway;
  late ReceiptController controller;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp(
      'receipt-controller-test-',
    );
    hostStore = HostStore(
      Directory('${temporary.path}/host'),
      installId: 'host-1',
    );
    gateway = FakeGateway();
    controller = ReceiptController(gateway: gateway, hostStore: hostStore);
  });

  tearDown(() async {
    await controller.releaseOwner();
    await temporary.delete(recursive: true);
  });

  test('startup inspects durable state and never reads lost data', () async {
    await controller.start();
    expect(gateway.initializeCalls, 1);
    expect(gateway.inspectCalls, 1);
    expect(gateway.recoverCalls, 0);
    expect(controller.initialized, isTrue);
  });

  test(
    'an empty read keeps pending work and a later check recovers it',
    () async {
      final PendingPick pending = pendingPick();
      gateway.inspectReport = emptyReport(pendingPicks: <PendingPick>[pending]);
      gateway.recoverQueue.add(
        emptyReport(pendingPicks: <PendingPick>[pending]),
      );
      gateway.recoverQueue.add(
        emptyReport(
          outstanding: <RecoveredCandidate>[recoveredCandidate()],
          upstreamEmpty: false,
        ),
      );
      await controller.start();
      await controller.checkForLostData();
      expect(gateway.recoverCalls, 1);
      expect(controller.pendingPicks, hasLength(1));
      expect(controller.status, contains('Nothing returned yet'));
      await controller.checkForLostData();
      expect(gateway.recoverCalls, 2);
      expect(controller.candidates, hasLength(1));
    },
  );

  test('recovery never attaches without explicit confirmation', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[recoveredCandidate()],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    expect(controller.candidates, hasLength(1));
    expect(gateway.acceptCalls, 0);
    expect(controller.host!.attachments, isEmpty);

    final CandidateView view = controller.candidates.single;
    controller.selectContext(
      view.candidate.id,
      view.candidate.candidateContexts.single.requestId,
    );
    await controller.confirmAttach(view.candidate.id);
    expect(gateway.acceptCalls, 1);
    expect(controller.host!.attachments, hasLength(1));
  });

  test('a wrong active draft blocks the attach and saves nothing', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[
        recoveredCandidate(
          contexts: <CandidateContext>[
            candidateContext(
              context: contextFor(
                key: 'draft-taxi/receipt',
                draftId: 'draft-taxi',
                draftRevision: 1,
              ),
            ),
          ],
        ),
      ],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    final CandidateView view = controller.candidates.single;
    controller.selectContext(
      view.candidate.id,
      view.candidate.candidateContexts.single.requestId,
    );
    await controller.confirmAttach(view.candidate.id);
    expect(gateway.acceptCalls, 0);
    expect(controller.host!.attachments, isEmpty);
    expect(controller.error, contains('active draft changed'));
  });

  test('a different host identity blocks the attach', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[
        recoveredCandidate(
          contexts: <CandidateContext>[
            candidateContext(context: contextFor(hostId: 'other-host')),
          ],
        ),
      ],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    final CandidateView view = controller.candidates.single;
    controller.selectContext(
      view.candidate.id,
      view.candidate.candidateContexts.single.requestId,
    );
    await controller.confirmAttach(view.candidate.id);
    expect(gateway.acceptCalls, 0);
    expect(controller.error, contains('different app installation'));
  });

  test('an ambiguous candidate selects no first context silently', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[
        recoveredCandidate(
          outcome: CandidateOutcome.ambiguous,
          contexts: <CandidateContext>[
            candidateContext(requestId: 'request-old'),
            candidateContext(
              requestId: 'request-new',
              context: contextFor(key: 'draft-lunch/receipt'),
            ),
          ],
        ),
      ],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    final CandidateView view = controller.candidates.single;
    expect(view.selectedRequestId, isNull);
    await controller.confirmAttach(view.candidate.id);
    expect(gateway.acceptCalls, 0);
    expect(controller.error, contains('Choose a request context'));
  });

  test('an orphaned candidate cannot be attached', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[
        recoveredCandidate(
          outcome: CandidateOutcome.orphaned,
          contexts: const <CandidateContext>[],
        ),
      ],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    expect(controller.candidates.single.candidate.candidateContexts, isEmpty);
    await controller.confirmAttach(controller.candidates.single.candidate.id);
    expect(gateway.acceptCalls, 0);
  });

  test('a failed host save leaves the candidate unresolved', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[recoveredCandidate()],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    final CandidateView view = controller.candidates.single;
    controller.selectContext(
      view.candidate.id,
      view.candidate.candidateContexts.single.requestId,
    );
    // Make the attachment directory impossible to create.
    final File blocker = File('${temporary.path}/host/attachments');
    await blocker.create(recursive: true);
    await controller.confirmAttach(view.candidate.id);
    expect(gateway.acceptCalls, 0);
    expect(controller.host!.attachments, isEmpty);
    expect(controller.error, isNotNull);
  });

  test('a duplicate confirmation does not duplicate the attachment', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[recoveredCandidate()],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    final CandidateView view = controller.candidates.single;
    controller.selectContext(
      view.candidate.id,
      view.candidate.candidateContexts.single.requestId,
    );
    await controller.confirmAttach(view.candidate.id);
    expect(controller.host!.attachments, hasLength(1));
    await controller.confirmAttach(view.candidate.id);
    expect(controller.host!.attachments, hasLength(1));
    expect(gateway.acceptCalls, 1);
  });

  test('cancellation is explicit and attaches nothing', () async {
    gateway.pickOutcome = const PickCancelled();
    await controller.start();
    await controller.pick(PickSource.gallery);
    expect(controller.status, contains('cancelled'));
    expect(controller.host!.attachments, isEmpty);
  });

  test('discard resolves the candidate', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[recoveredCandidate()],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    await controller.discard('candidate-1');
    expect(gateway.discardCalls, 1);
    expect(controller.candidates, isEmpty);
  });

  test(
    'attachments survive a new controller over the same host store',
    () async {
      gateway.inspectReport = emptyReport(
        outstanding: <RecoveredCandidate>[recoveredCandidate()],
        upstreamEmpty: false,
      );
      await controller.start();
      await controller.checkForLostData();
      final CandidateView view = controller.candidates.single;
      controller.selectContext(
        view.candidate.id,
        view.candidate.candidateContexts.single.requestId,
      );
      await controller.confirmAttach(view.candidate.id);
      expect(controller.host!.attachments, hasLength(1));

      final FakeGateway secondGateway = FakeGateway();
      final ReceiptController second = ReceiptController(
        gateway: secondGateway,
        hostStore: HostStore(Directory('${temporary.path}/host')),
      );
      await second.start();
      expect(second.activeAttachments, hasLength(1));
      await second.releaseOwner();
    },
  );

  test(
    'an overlapping pick is refused without starting a second pick',
    () async {
      await controller.start();
      gateway.pickGate = Completer<void>();
      final Future<void> first = controller.pick(PickSource.gallery);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await controller.pick(PickSource.camera);
      expect(gateway.pickCalls, 1);
      expect(controller.status, contains('Another action'));
      gateway.pickGate!.complete();
      await first;
    },
  );

  test('retain persists the full reference including the owner id', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[recoveredCandidate()],
      upstreamEmpty: false,
    );
    gateway.retainMedia = storedMedia();
    gateway.retainResult = const ResolutionResult(ResolutionStatus.resolved);
    await controller.start();
    await controller.checkForLostData();
    await controller.retain('candidate-1');
    expect(gateway.retainCalls, 1);
    expect(controller.retained, hasLength(1));
    expect(controller.retained.single.ownerId, isNotNull);
  });

  test('abandon closes a pending request explicitly', () async {
    gateway.inspectReport = emptyReport(
      pendingPicks: <PendingPick>[pendingPick()],
    );
    await controller.start();
    await controller.abandonPending('request-1');
    expect(gateway.abandonCalls, 1);
    expect(controller.status, contains('Pending request closed'));
  });

  test('a storage failure is shown without crashing', () async {
    gateway.initializeError = const RecoveryStorageException(
      RecoveryStorageFailure.corrupted,
    );
    await controller.start();
    expect(controller.initialized, isFalse);
    expect(controller.storageError, contains('damaged'));
  });

  test('an unreadable copy is never accepted', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[recoveredCandidate()],
      upstreamEmpty: false,
    );
    gateway.failReadMedia = true;
    await controller.start();
    await controller.checkForLostData();
    final CandidateView view = controller.candidates.single;
    controller.selectContext(
      view.candidate.id,
      view.candidate.candidateContexts.single.requestId,
    );
    await controller.confirmAttach(view.candidate.id);
    expect(gateway.acceptCalls, 0);
    expect(controller.error, contains('not readable'));
  });

  test('a failed copy cannot be attached', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[
        recoveredCandidate(copyState: CopyState.failed, media: null),
      ],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    final CandidateView view = controller.candidates.single;
    controller.selectContext(
      view.candidate.id,
      view.candidate.candidateContexts.single.requestId,
    );
    await controller.confirmAttach(view.candidate.id);
    expect(gateway.acceptCalls, 0);
    expect(controller.error, contains('complete, readable copy'));
  });

  test('a mediaUnavailable accept leaves no attachment', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[recoveredCandidate()],
      upstreamEmpty: false,
    );
    gateway.acceptResult = const ResolutionResult(
      ResolutionStatus.mediaUnavailable,
    );
    await controller.start();
    await controller.checkForLostData();
    final CandidateView view = controller.candidates.single;
    controller.selectContext(
      view.candidate.id,
      view.candidate.candidateContexts.single.requestId,
    );
    await controller.confirmAttach(view.candidate.id);
    expect(gateway.acceptCalls, 1);
    expect(controller.host!.attachments, isEmpty);
    expect(controller.error, contains('readable copy'));
  });

  test('an expired context is refused at confirmation', () async {
    gateway.inspectReport = emptyReport(
      outstanding: <RecoveredCandidate>[
        recoveredCandidate(
          outcome: CandidateOutcome.expired,
          contexts: <CandidateContext>[
            candidateContext(
              requestedAt: DateTime.now().toUtc().subtract(
                const Duration(hours: 2),
              ),
              ttl: const Duration(hours: 1),
            ),
          ],
        ),
      ],
      upstreamEmpty: false,
    );
    await controller.start();
    await controller.checkForLostData();
    final CandidateView view = controller.candidates.single;
    controller.selectContext(
      view.candidate.id,
      view.candidate.candidateContexts.single.requestId,
    );
    await controller.confirmAttach(view.candidate.id);
    expect(gateway.acceptCalls, 0);
    expect(controller.error, contains('expired'));
  });
}
