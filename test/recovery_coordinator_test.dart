import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/coordinator/picker_adapter.dart';
import 'package:picker_recovery/src/coordinator/recovery_coordinator.dart';
import 'package:picker_recovery/src/journal/file_journal_store.dart';
import 'package:picker_recovery/src/journal/journal_exceptions.dart' as journal;
import 'package:picker_recovery/src/journal/journal_records.dart';
import 'package:picker_recovery/src/journal/journal_store.dart';
import 'package:picker_recovery/src/media/file_media_store.dart';
import 'package:picker_recovery/src/media/media_exceptions.dart';
import 'package:picker_recovery/src/media/media_store.dart';

import 'support/recovery_fakes.dart';

RequestRecord pendingRequest(
  String id, {
  DateTime? requestedAt,
  Duration ttl = const Duration(hours: 24),
  PickContext? context,
}) {
  final DateTime at = requestedAt ?? DateTime.utc(2026, 12, 20, 12);
  return RequestRecord(
    id: id,
    source: PickSource.gallery,
    context: context ?? PickContext(key: 'draft/$id'),
    requestedAt: at,
    expiresAt: at.add(ttl),
  );
}

CandidateRecord orphanCandidate(String id, {DateTime? recoveredAt}) =>
    CandidateRecord(
      id: id,
      recoveredAt: recoveredAt ?? DateTime.utc(2026, 12, 20, 12, 30),
      outcome: CandidateOutcome.orphaned,
      copyState: CopyState.failed,
    );

RequestRecord abandonedRequest(
  String id, {
  DateTime? requestedAt,
  DateTime? closedAt,
}) {
  final DateTime at = requestedAt ?? DateTime.utc(2026, 12, 20, 10);
  return RequestRecord(
    id: id,
    source: PickSource.gallery,
    context: PickContext(key: 'draft/$id'),
    requestedAt: at,
    expiresAt: at.add(const Duration(hours: 24)),
    status: RequestStatus.abandoned,
    closedAt: closedAt ?? at.add(const Duration(minutes: 30)),
  );
}

LostPickData lostImage(String path) =>
    LostPickData(files: <String>[path], kind: LostPickKind.image);

RequestRecord acceptedRequest(
  String id, {
  DateTime? requestedAt,
  DateTime? closedAt,
}) {
  final DateTime at = requestedAt ?? DateTime.utc(2026, 12, 20, 10);
  return RequestRecord(
    id: id,
    source: PickSource.gallery,
    context: PickContext(key: 'draft/$id'),
    requestedAt: at,
    expiresAt: at.add(const Duration(hours: 24)),
    status: RequestStatus.accepted,
    closedAt: closedAt ?? at.add(const Duration(hours: 1)),
  );
}

CandidateRecord candidateFor(
  RequestRecord request, {
  String id = 'cand_a',
  StoredMedia? media,
  CopyState? copyState,
  CandidateResolution resolution = CandidateResolution.unresolved,
  DateTime? resolvedAt,
}) {
  final DateTime recoveredAt = request.requestedAt.add(
    const Duration(minutes: 30),
  );
  final DateTime? resolved = resolution == CandidateResolution.unresolved
      ? null
      : (resolvedAt ?? recoveredAt.add(const Duration(minutes: 30)));
  return CandidateRecord(
    id: id,
    recoveredAt: recoveredAt,
    outcome: CandidateOutcome.candidate,
    contexts: <CandidateContext>[
      CandidateContext(
        requestId: request.id,
        context: request.context,
        requestedAt: request.requestedAt,
        expiresAt: request.expiresAt,
      ),
    ],
    media: media,
    copyState:
        copyState ?? (media == null ? CopyState.failed : CopyState.complete),
    resolution: resolution,
    resolvedAt: resolved,
    acceptedRequestId: resolution == CandidateResolution.accepted
        ? request.id
        : null,
  );
}

Future<StoredMedia> seedMedia(
  CoordinatorHarness harness, {
  List<int> bytes = const <int>[1, 2, 3, 4],
}) async {
  final File source = await harness.source('media.bin', bytes: bytes);
  return harness.media.copyFrom(source.path);
}

File mediaFile(CoordinatorHarness harness, StoredMedia media) => File(
  joinPath(
    harness.mediaRoot.path,
    media.relativePath.replaceAll('/', Platform.pathSeparator),
  ),
);

void main() {
  group('initialization', () {
    test('a fresh root loads empty without creating a journal file', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);

      expect(harness.coordinator.journalHealth, JournalHealth.fresh);
      expect(
        await File(joinPath(harness.journalRoot.path, kJournalFileName))
            .exists(),
        isFalse,
      );
    });

    test('initialize is idempotent', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        initialize: false,
      );
      addTearDown(harness.dispose);

      await harness.coordinator.initialize();
      await harness.coordinator.initialize();
      expect(harness.coordinator.journalHealth, JournalHealth.fresh);
    });

    test('close is idempotent and later operations fail', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);

      await harness.coordinator.close();
      await harness.coordinator.close();

      await expectLater(
        harness.coordinator.pickImage(
          source: PickSource.camera,
          context: PickContext(key: 'draft/x'),
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        harness.coordinator.recoverLostData(),
        throwsA(isA<StateError>()),
      );
      expect(harness.adapter.pickCalls, 0);
      expect(harness.adapter.lostCalls, 0);
    });

    test('close waits for an in-flight pick', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final Completer<void> gate = Completer<void>();
      final Completer<void> launched = Completer<void>();
      harness.adapter.pickGate = gate;
      harness.adapter.onPick = () => launched.complete();
      harness.adapter.pickResults.add('/cache/photo.jpg');

      final Future<PickOutcome> pick = harness.coordinator.pickImage(
        source: PickSource.camera,
        context: PickContext(key: 'draft/x'),
      );
      await launched.future;
      expect(harness.adapter.pickCalls, 1);

      bool closed = false;
      final Future<void> closing = harness.coordinator.close().then((void _) {
        closed = true;
      });
      await pumpEventQueue();
      expect(closed, isFalse);

      gate.complete();
      await pick;
      await closing;
      expect(closed, isTrue);
    });

    test('an unsupported journal version is never read as empty', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        initialize: false,
      );
      addTearDown(harness.dispose);
      await harness.journalRoot.create(recursive: true);
      final File primary = File(
        joinPath(harness.journalRoot.path, kJournalFileName),
      );
      await primary.writeAsString('{"schemaVersion": 99}', flush: true);
      final List<int> before = await primary.readAsBytes();

      await expectLater(
        harness.coordinator.initialize(),
        throwsA(
          isA<RecoveryStorageException>().having(
            (RecoveryStorageException error) => error.reason,
            'reason',
            RecoveryStorageFailure.unsupportedVersion,
          ),
        ),
      );
      await expectLater(
        harness.coordinator.recoverLostData(),
        throwsA(
          isA<RecoveryStorageException>().having(
            (RecoveryStorageException error) => error.reason,
            'reason',
            RecoveryStorageFailure.unsupportedVersion,
          ),
        ),
      );

      expect(harness.adapter.lostCalls, 0);
      expect(await primary.readAsBytes(), before);
    });
  });

  group('picking', () {
    test('persists the request before launching the picker', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      JournalState? observed;
      harness.adapter.onPick = () async {
        observed = await harness.readJournal();
      };
      harness.adapter.pickResults.add('/cache/photo.jpg');

      final PickOutcome outcome = await harness.coordinator.pickImage(
        source: PickSource.camera,
        context: PickContext(key: 'draft/photo'),
      );

      expect(outcome, isA<PickCompleted>());
      expect((outcome as PickCompleted).path, '/cache/photo.jpg');
      expect(observed, isNotNull);
      expect(observed!.requests, hasLength(1));
      expect(observed!.requests.single.status, RequestStatus.pending);
      expect((await harness.readJournal()).requests, isEmpty);
    });

    test('a normal empty picker result is a cancellation', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);

      final PickOutcome outcome = await harness.coordinator.pickImage(
        source: PickSource.gallery,
        context: PickContext(key: 'draft/x'),
      );

      expect(outcome, isA<PickCancelled>());
      expect(harness.adapter.pickCalls, 1);
      expect((await harness.readJournal()).requests, isEmpty);
    });

    test('a picker exception is a failure, not a cancellation', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StateError error = StateError('picker broke');
      harness.adapter.pickResults.add(error);

      final PickOutcome outcome = await harness.coordinator.pickImage(
        source: PickSource.gallery,
        context: PickContext(key: 'draft/x'),
      );

      expect(outcome, isA<PickFailed>());
      expect((outcome as PickFailed).error, same(error));
      expect((await harness.readJournal()).requests, isEmpty);
    });

    test('a second pick is rejected while one is in flight', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final Completer<void> gate = Completer<void>();
      harness.adapter.pickGate = gate;
      harness.adapter.pickResults.add('/cache/photo.jpg');

      final Future<PickOutcome> first = harness.coordinator.pickImage(
        source: PickSource.camera,
        context: PickContext(key: 'draft/a'),
      );
      await pumpEventQueue();

      await expectLater(
        harness.coordinator.pickImage(
          source: PickSource.gallery,
          context: PickContext(key: 'draft/b'),
        ),
        throwsA(isA<PickerRecoveryBusyException>()),
      );
      expect(harness.adapter.pickCalls, 1);

      gate.complete();
      await first;
    });

    test('a restored pending request blocks a new pick', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(requests: <RequestRecord>[pendingRequest('req_old')]);
      await harness.restart();

      await expectLater(
        harness.coordinator.pickImage(
          source: PickSource.camera,
          context: PickContext(key: 'draft/new'),
        ),
        throwsA(
          isA<PickerRecoveryBusyException>().having(
            (PickerRecoveryBusyException e) => e.blockingId,
            'blockingId',
            'req_old',
          ),
        ),
      );
      expect(harness.adapter.pickCalls, 0);
    });

    test('an outstanding candidate blocks a new pick', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(
        candidates: <CandidateRecord>[orphanCandidate('cand_old')],
      );
      await harness.restart();

      await expectLater(
        harness.coordinator.pickImage(
          source: PickSource.camera,
          context: PickContext(key: 'draft/new'),
        ),
        throwsA(isA<PickerRecoveryBusyException>()),
      );
      expect(harness.adapter.pickCalls, 0);
    });

    test('a persistence failure aborts the launch', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        journalFaults: throwOnUpdate(0),
      );
      addTearDown(harness.dispose);

      await expectLater(
        harness.coordinator.pickImage(
          source: PickSource.camera,
          context: PickContext(key: 'draft/x'),
        ),
        throwsA(isA<RecoveryPersistenceException>()),
      );

      expect(harness.adapter.pickCalls, 0);
      expect((await harness.readJournal()).requests, isEmpty);
    });

    test(
      'a durable completion failure keeps the outcome and a stale request',
      () async {
        final CoordinatorHarness harness = await CoordinatorHarness.create(
          journalFaults: throwOnUpdate(1),
        );
        addTearDown(harness.dispose);
        harness.adapter.pickResults.add('/cache/photo.jpg');

        final PickOutcome outcome = await harness.coordinator.pickImage(
          source: PickSource.camera,
          context: PickContext(key: 'draft/x'),
        );

        expect(outcome, isA<PickCompleted>());
        expect(harness.coordinator.persistenceDegraded, isTrue);
        final JournalState stale = await harness.readJournal();
        expect(stale.pendingRequest, isNotNull);

        await harness.restart();
        final report = await harness.coordinator.recoverLostData();
        expect(report.pendingPicks, hasLength(1));
        expect(harness.adapter.lostCalls, 1);

        await harness.coordinator.abandon(stale.pendingRequest!.id);
        expect((await harness.readJournal()).pendingRequest, isNull);
      },
    );
  });

  group('recovery', () {
    test('an empty read preserves the pending request', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(requests: <RequestRecord>[pendingRequest('req_a')]);
      await harness.restart();
      final JournalState before = await harness.readJournal();

      final report = await harness.coordinator.recoverLostData();

      expect(report.upstreamEmpty, isTrue);
      expect(report.newCandidates, isEmpty);
      expect(report.pendingPicks, hasLength(1));
      expect(report.hasUnresolvedWork, isTrue);
      expect(report.toString(), contains('RecoveryReport'));
      expect(report.pendingPicks.single.toString(), contains('PendingPick'));
      expect(harness.adapter.lostCalls, 1);
      expect(await harness.readJournal(), before);
    });

    test('an early empty read followed by a file recovers', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(requests: <RequestRecord>[pendingRequest('req_a')]);
      await harness.restart();
      final File source = await harness.source('photo.jpg');

      final first = await harness.coordinator.recoverLostData();
      expect(first.upstreamEmpty, isTrue);
      expect((await harness.readJournal()).pendingRequest, isNotNull);

      harness.adapter.lostResults.add(lostImage(source.path));
      final second = await harness.coordinator.recoverLostData();

      expect(second.upstreamEmpty, isFalse);
      expect(second.newCandidates, hasLength(1));
      expect(second.newCandidates.single.outcome, CandidateOutcome.candidate);
      expect(second.newCandidates.single.copyState, CopyState.complete);
      expect(harness.adapter.lostCalls, 2);
    });

    test('a repeated read never duplicates an outstanding payload', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final File source = await harness.source('photo.jpg');
      harness.adapter.lostResults.add(lostImage(source.path));

      await harness.coordinator.recoverLostData();
      final JournalState afterFirst = await harness.readJournal();
      final report = await harness.coordinator.recoverLostData();

      expect(report.blocked, RecoveryBlock.outstandingCandidate);
      expect(report.outstanding, hasLength(1));
      expect(harness.adapter.lostCalls, 1);
      expect(await harness.readJournal(), afterFirst);
    });

    test('overlapping callers share one destructive read', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final Completer<void> gate = Completer<void>();
      harness.adapter.lostGate = gate;

      final Future<RecoveryReport> first = harness.coordinator
          .recoverLostData();
      final Future<RecoveryReport> second = harness.coordinator
          .recoverLostData();
      gate.complete();
      final List<RecoveryReport> reports = await Future.wait(
        <Future<RecoveryReport>>[first, second],
      );

      expect(harness.adapter.lostCalls, 1);
      expect(identical(reports[0], reports[1]), isTrue);
    });

    test('recovery during an active pick is rejected', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final Completer<void> gate = Completer<void>();
      harness.adapter.pickGate = gate;

      final Future<PickOutcome> pick = harness.coordinator.pickImage(
        source: PickSource.camera,
        context: PickContext(key: 'draft/x'),
      );
      await pumpEventQueue();

      await expectLater(
        harness.coordinator.recoverLostData(),
        throwsA(isA<StateError>()),
      );
      expect(harness.adapter.lostCalls, 0);

      gate.complete();
      await pick;
    });

    test('a pick during recovery is busy', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final Completer<void> gate = Completer<void>();
      harness.adapter.lostGate = gate;

      final Future<RecoveryReport> recovery = harness.coordinator
          .recoverLostData();
      await pumpEventQueue();

      await expectLater(
        harness.coordinator.pickImage(
          source: PickSource.camera,
          context: PickContext(key: 'draft/x'),
        ),
        throwsA(isA<PickerRecoveryBusyException>()),
      );
      expect(harness.adapter.pickCalls, 0);

      gate.complete();
      await recovery;
      final PickOutcome outcome = await harness.coordinator.pickImage(
        source: PickSource.camera,
        context: PickContext(key: 'draft/x'),
      );
      expect(outcome, isA<PickCancelled>());
    });

    test('an upstream exception is reported sanitized', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(requests: <RequestRecord>[pendingRequest('req_a')]);
      await harness.restart();
      final JournalState before = await harness.readJournal();
      harness.adapter.lostResults.add(StateError('secret /private/path'));

      final report = await harness.coordinator.recoverLostData();

      expect(report.upstreamError, isNotNull);
      expect(report.upstreamError, isNot(contains('secret')));
      expect(report.upstreamError, isNot(contains('private')));
      expect(report.upstreamEmpty, isTrue);
      expect(await harness.readJournal(), before);
    });

    test('an error-only payload is an unknown candidate', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      harness.adapter.lostResults.add(
        const LostPickData(
          errorCode: 'E_IO',
          errorMessage: 'secret /private/path',
        ),
      );

      final report = await harness.coordinator.recoverLostData();

      expect(report.newCandidates, hasLength(1));
      expect(report.newCandidates.single.outcome, CandidateOutcome.unknown);
      expect(report.newCandidates.single.copyState, CopyState.none);
      expect(report.newCandidates.single.media, isNull);
      expect(report.upstreamError, isNotNull);
      expect(report.upstreamError, isNot(contains('secret')));
      expect((await harness.readJournal()).unresolvedCandidate, isNotNull);
    });

    test('one active request yields a candidate with durable media', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final File source = await harness.source(
        'photo.jpg',
        bytes: <int>[1, 2, 3, 4],
      );
      await harness.seed(requests: <RequestRecord>[pendingRequest('req_a')]);
      await harness.restart();
      harness.adapter.lostResults.add(lostImage(source.path));

      final report = await harness.coordinator.recoverLostData();
      final RecoveredCandidate candidate = report.newCandidates.single;

      expect(candidate.outcome, CandidateOutcome.candidate);
      expect(candidate.candidateContexts.single.requestId, 'req_a');
      expect(candidate.media, isNotNull);
      final MediaInventory inventory = await harness.inventory();
      expect(inventory.committed, contains(candidate.media));
      expect(await source.readAsBytes(), <int>[1, 2, 3, 4]);
    });

    test('an older abandoned request makes a payload ambiguous', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final File source = await harness.source('photo.jpg');
      await harness.seed(
        requests: <RequestRecord>[
          abandonedRequest(
            'req_old',
            requestedAt: DateTime.utc(2026, 12, 20, 10),
          ),
          pendingRequest(
            'req_new',
            requestedAt: DateTime.utc(2026, 12, 20, 12),
          ),
        ],
      );
      await harness.restart();
      harness.adapter.lostResults.add(lostImage(source.path));

      final report = await harness.coordinator.recoverLostData();
      final RecoveredCandidate candidate = report.newCandidates.single;

      expect(candidate.outcome, CandidateOutcome.ambiguous);
      expect(
        candidate.candidateContexts.map(
          (CandidateContext context) => context.requestId,
        ),
        <String>['req_old', 'req_new'],
      );
    });

    test('an expired context is classified at recoveredAt', () async {
      final DateTime base = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: base.add(const Duration(hours: 2)),
      );
      addTearDown(harness.dispose);
      final File source = await harness.source('photo.jpg');
      await harness.seed(
        requests: <RequestRecord>[
          pendingRequest(
            'req_old',
            requestedAt: base,
            ttl: const Duration(hours: 1),
          ),
        ],
      );
      await harness.restart();
      harness.adapter.lostResults.add(lostImage(source.path));

      final report = await harness.coordinator.recoverLostData();
      final RecoveredCandidate candidate = report.newCandidates.single;

      expect(candidate.outcome, CandidateOutcome.expired);
      expect(candidate.candidateContexts.single.requestId, 'req_old');
      expect(report.expiredRequestIds, contains('req_old'));
    });

    test('no request yields an orphaned payload', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final File source = await harness.source('photo.jpg');
      harness.adapter.lostResults.add(lostImage(source.path));

      final report = await harness.coordinator.recoverLostData();
      final RecoveredCandidate candidate = report.newCandidates.single;

      expect(candidate.outcome, CandidateOutcome.orphaned);
      expect(candidate.candidateContexts, isEmpty);
    });

    test('a video payload against an image request conflicts', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final File source = await harness.source('clip.mp4');
      await harness.seed(requests: <RequestRecord>[pendingRequest('req_a')]);
      await harness.restart();
      harness.adapter.lostResults.add(
        LostPickData(files: <String>[source.path], kind: LostPickKind.video),
      );

      final report = await harness.coordinator.recoverLostData();
      final RecoveredCandidate candidate = report.newCandidates.single;

      expect(candidate.outcome, CandidateOutcome.conflicting);
      expect(candidate.candidateContexts, isEmpty);
    });

    test(
      'classification is frozen at recoveredAt across clock changes',
      () async {
        final DateTime base = DateTime.utc(2026, 12, 20, 12);
        final CoordinatorHarness harness = await CoordinatorHarness.create(
          now: base,
        );
        addTearDown(harness.dispose);
        final File source = await harness.source('photo.jpg');
        await harness.seed(
          requests: <RequestRecord>[
            pendingRequest(
              'req_a',
              requestedAt: base,
              ttl: const Duration(hours: 1),
            ),
          ],
        );
        await harness.restart();
        harness.adapter.lostResults.add(lostImage(source.path));

        final report = await harness.coordinator.recoverLostData();
        expect(report.newCandidates.single.outcome, CandidateOutcome.candidate);

        harness.clock.advance(const Duration(hours: 2));
        await harness.restart();
        final later = await harness.coordinator.recoverLostData();

        expect(later.blocked, RecoveryBlock.outstandingCandidate);
        expect(later.outstanding.single.outcome, CandidateOutcome.candidate);
        expect(later.expiredRequestIds, contains('req_a'));
      },
    );

    test('a failed copy leaves an outstanding failed candidate', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      harness.adapter.lostResults.add(
        lostImage(joinPath(harness.sourceRoot.path, 'missing.jpg')),
      );

      final report = await harness.coordinator.recoverLostData();
      final RecoveredCandidate candidate = report.newCandidates.single;

      expect(candidate.copyState, CopyState.failed);
      expect(candidate.media, isNull);
      expect(report.warning, isNotNull);
      expect(harness.coordinator.warning, isNotNull);
      expect((await harness.inventory()).committed, isEmpty);
    });

    test(
      'a copy that succeeds before a journal failure is preserved',
      () async {
        final CoordinatorHarness harness = await CoordinatorHarness.create(
          journalFaults: throwOnUpdate(1),
        );
        addTearDown(harness.dispose);
        final File source = await harness.source('photo.jpg');
        harness.adapter.lostResults.add(lostImage(source.path));

        final report = await harness.coordinator.recoverLostData();

        expect(report.persistenceDegraded, isTrue);
        expect(report.newCandidates.single.copyState, CopyState.complete);
        expect(report.newCandidates.single.media, isNotNull);
        final JournalState committed = await harness.readJournal();
        expect(committed.candidates.single.copyState, CopyState.pending);
        expect(committed.candidates.single.media, isNull);
        expect((await harness.inventory()).committed, hasLength(1));

        await harness.restart();
        final blocked = await harness.coordinator.recoverLostData();
        expect(blocked.blocked, RecoveryBlock.outstandingCandidate);
        expect(blocked.outstanding.single.copyState, CopyState.pending);
      },
    );

    test('a failed initial journal write still preserves the bytes', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        journalFaults: throwOnUpdate(0),
      );
      addTearDown(harness.dispose);
      final File source = await harness.source('photo.jpg');
      harness.adapter.lostResults.add(lostImage(source.path));

      final report = await harness.coordinator.recoverLostData();

      expect(report.persistenceDegraded, isTrue);
      expect(report.newCandidates, hasLength(1));
      expect(report.newCandidates.single.copyState, CopyState.complete);
      expect(report.newCandidates.single.media, isNotNull);
      expect((await harness.readJournal()).candidates, isEmpty);
      expect((await harness.inventory()).committed, hasLength(1));
    });

    test('multiple upstream files are never truncated', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      final File first = await harness.source('first.jpg');
      final File second = await harness.source('second.jpg');
      harness.adapter.lostResults.add(
        LostPickData(
          files: <String>[first.path, second.path],
          kind: LostPickKind.image,
        ),
      );

      final report = await harness.coordinator.recoverLostData();
      final RecoveredCandidate candidate = report.newCandidates.single;

      expect(candidate.outcome, CandidateOutcome.conflicting);
      expect(candidate.media, isNull);
      expect(report.warning, isNotNull);
      expect(harness.recordingMedia!.copyCalls, 0);
      expect((await harness.inventory()).committed, isEmpty);
    });

    test('an outstanding candidate blocks another destructive read', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(
        candidates: <CandidateRecord>[orphanCandidate('cand_old')],
      );
      await harness.restart();

      final report = await harness.coordinator.recoverLostData();

      expect(report.blocked, RecoveryBlock.outstandingCandidate);
      expect(report.outstanding.single.id, 'cand_old');
      expect(harness.adapter.lostCalls, 0);
    });

    test('an unsupported adapter is reported without a read', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      harness.adapter.supports = false;

      final report = await harness.coordinator.recoverLostData();

      expect(report.blocked, RecoveryBlock.platformUnsupported);
      expect(report.upstreamAvailable, isFalse);
      expect(harness.adapter.lostCalls, 0);
    });

    test('independent recovery calls read upstream again', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);

      await harness.coordinator.recoverLostData();
      await harness.coordinator.recoverLostData();

      expect(harness.adapter.lostCalls, 2);
    });

    test('abandon closes a request but not an outstanding candidate', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final RequestRecord request = pendingRequest('req_a');
      final CandidateRecord candidate = CandidateRecord(
        id: 'cand_a',
        recoveredAt: request.requestedAt.add(const Duration(minutes: 30)),
        outcome: CandidateOutcome.candidate,
        contexts: <CandidateContext>[
          CandidateContext(
            requestId: request.id,
            context: request.context,
            requestedAt: request.requestedAt,
            expiresAt: request.expiresAt,
          ),
        ],
        copyState: CopyState.failed,
      );
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidate],
      );
      await harness.restart();

      final ResolutionResult result = await harness.coordinator.abandon(
        'req_a',
      );

      expect(result.status, ResolutionStatus.resolved);
      final JournalState state = await harness.readJournal();
      expect(state.requestById('req_a')!.status, RequestStatus.abandoned);
      expect(state.unresolvedCandidate, isNotNull);
    });

    test('abandoning a pending request allows the next pick', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(requests: <RequestRecord>[pendingRequest('req_a')]);
      await harness.restart();

      await harness.coordinator.abandon('req_a');
      final PickOutcome outcome = await harness.coordinator.pickImage(
        source: PickSource.gallery,
        context: PickContext(key: 'draft/new'),
      );

      expect(outcome, isA<PickCancelled>());
      final JournalState state = await harness.readJournal();
      expect(state.pendingRequest, isNull);
      expect(state.requests.single.status, RequestStatus.abandoned);
    });
  });

  group('resolution', () {
    test('accept persists before deleting media and is idempotent', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      harness.recordingMedia!.onDelete = () async {
        expect(
          (await harness.readJournal()).candidateById('cand_a')!.resolution,
          CandidateResolution.accepted,
        );
      };

      final ResolutionResult result = await harness.coordinator.accept(
        'cand_a',
        requestId: 'req_a',
      );

      expect(result.status, ResolutionStatus.resolved);
      expect(harness.recordingMedia!.deleteCalls, 1);
      expect((await harness.inventory()).committed, isEmpty);
      final JournalState state = await harness.readJournal();
      expect(
        state.candidateById('cand_a')!.resolution,
        CandidateResolution.accepted,
      );
      expect(state.requestById('req_a')!.status, RequestStatus.accepted);

      final ResolutionResult repeated = await harness.coordinator.accept(
        'cand_a',
        requestId: 'req_a',
      );
      expect(repeated.status, ResolutionStatus.alreadyResolved);
      expect(harness.recordingMedia!.deleteCalls, 1);
    });

    test('a media cleanup failure keeps the decision and the media', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      harness.recordingMedia!.forcedDeleteOutcome = MediaCleanupOutcome.failed;

      final ResolutionResult result = await harness.coordinator.accept(
        'cand_a',
        requestId: 'req_a',
      );

      expect(result.status, ResolutionStatus.mediaCleanupFailed);
      expect(result.media, media);
      expect(
        (await harness.readJournal()).candidateById('cand_a')!.resolution,
        CandidateResolution.accepted,
      );
      expect((await harness.inventory()).committed, contains(media));
      final ResolutionResult repeated = await harness.coordinator.accept(
        'cand_a',
        requestId: 'req_a',
      );
      expect(repeated.status, ResolutionStatus.alreadyResolved);
      expect(harness.recordingMedia!.deleteCalls, 1);
    });

    test('discard closes a single-context request and deletes media', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart();

      final ResolutionResult result = await harness.coordinator.discard(
        'cand_a',
      );

      expect(result.status, ResolutionStatus.resolved);
      final JournalState state = await harness.readJournal();
      expect(
        state.candidateById('cand_a')!.resolution,
        CandidateResolution.discarded,
      );
      expect(state.requestById('req_a')!.status, RequestStatus.discarded);
      expect((await harness.inventory()).committed, isEmpty);
    });

    test('retain transfers media to the caller and keeps it', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      await harness.seed(
        candidates: <CandidateRecord>[
          CandidateRecord(
            id: 'cand_a',
            recoveredAt: DateTime.utc(2026, 12, 20, 12, 30),
            outcome: CandidateOutcome.orphaned,
            copyState: CopyState.complete,
            media: media,
          ),
        ],
      );
      await harness.restart();

      final ResolutionResult result = await harness.coordinator.retain(
        'cand_a',
      );

      expect(result.status, ResolutionStatus.resolved);
      expect(result.media, media);
      expect(
        (await harness.readJournal()).candidateById('cand_a')!.resolution,
        CandidateResolution.retained,
      );
      expect((await harness.inventory()).committed, contains(media));
      expect(
        (await harness.coordinator.retain('cand_a')).status,
        ResolutionStatus.alreadyResolved,
      );
    });

    test('unknown ids are reported, not thrown', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);

      expect(
        (await harness.coordinator.discard('missing')).status,
        ResolutionStatus.notFound,
      );
      expect(
        (await harness.coordinator.retain('missing')).status,
        ResolutionStatus.notFound,
      );
      expect(
        (await harness.coordinator.abandon('missing')).status,
        ResolutionStatus.notFound,
      );
    });

    test('accept rejects an unknown or unrelated request', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final RequestRecord pending = pendingRequest('req_a');
      final RequestRecord other = acceptedRequest('req_other');
      await harness.seed(
        requests: <RequestRecord>[pending, other],
        candidates: <CandidateRecord>[candidateFor(pending)],
      );
      await harness.restart();

      await expectLater(
        harness.coordinator.accept('cand_a', requestId: 'missing'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        harness.coordinator.accept('cand_a', requestId: 'req_other'),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        (await harness.readJournal()).candidateById('cand_a')!.resolution,
        CandidateResolution.unresolved,
      );
    });

    test('a repeated abandon is already resolved', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(requests: <RequestRecord>[pendingRequest('req_a')]);
      await harness.restart();

      expect(
        (await harness.coordinator.abandon('req_a')).status,
        ResolutionStatus.resolved,
      );
      expect(
        (await harness.coordinator.abandon('req_a')).status,
        ResolutionStatus.alreadyResolved,
      );
    });

    test('a degraded journal refuses resolution and recovery reads', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(
        candidates: <CandidateRecord>[orphanCandidate('cand_a')],
      );
      final File primary = File(
        joinPath(harness.journalRoot.path, kJournalFileName),
      );
      await primary.copy(
        joinPath(harness.journalRoot.path, kJournalBackupFileName),
      );
      await primary.delete();
      await harness.restart();

      expect(harness.coordinator.journalHealth, JournalHealth.degraded);
      await expectLater(
        harness.coordinator.retain('cand_a'),
        throwsA(isA<RecoveryUnavailableException>()),
      );
      await expectLater(
        harness.coordinator.pickImage(
          source: PickSource.camera,
          context: PickContext(key: 'draft/x'),
        ),
        throwsA(isA<RecoveryUnavailableException>()),
      );
      final RecoveryReport report = await harness.coordinator.recoverLostData();
      expect(report.blocked, RecoveryBlock.journalDegraded);
      expect(harness.adapter.lostCalls, 0);
    });

    test('a pending copy is not accepted or retained', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[
          candidateFor(request, copyState: CopyState.pending),
        ],
      );
      await harness.restart();

      expect(
        (await harness.coordinator.accept('cand_a', requestId: 'req_a')).status,
        ResolutionStatus.mediaUnavailable,
      );
      expect(
        (await harness.coordinator.retain('cand_a')).status,
        ResolutionStatus.mediaUnavailable,
      );
      expect(
        (await harness.readJournal()).candidateById('cand_a')!.resolution,
        CandidateResolution.unresolved,
      );
      expect(
        (await harness.coordinator.discard('cand_a')).status,
        ResolutionStatus.resolved,
      );
    });

    test('a failed copy is not accepted or retained', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request)],
      );
      await harness.restart();

      expect(
        (await harness.coordinator.accept('cand_a', requestId: 'req_a')).status,
        ResolutionStatus.mediaUnavailable,
      );
      expect(
        (await harness.coordinator.retain('cand_a')).status,
        ResolutionStatus.mediaUnavailable,
      );
    });

    test('an unverifiable copy is not accepted or retained', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      harness.recordingMedia!.canReadError = const MediaReferenceException();

      expect(
        (await harness.coordinator.accept('cand_a', requestId: 'req_a')).status,
        ResolutionStatus.mediaUnavailable,
      );
      expect(
        (await harness.coordinator.retain('cand_a')).status,
        ResolutionStatus.mediaUnavailable,
      );
    });

    test('a conflicting copy is never accepted as a recovery', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(
        candidates: <CandidateRecord>[
          CandidateRecord(
            id: 'cand_a',
            recoveredAt: DateTime.utc(2026, 12, 20, 12, 30),
            outcome: CandidateOutcome.conflicting,
            copyState: CopyState.failed,
          ),
        ],
      );
      await harness.restart();

      await expectLater(
        harness.coordinator.accept('cand_a', requestId: 'req_any'),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        (await harness.coordinator.retain('cand_a')).status,
        ResolutionStatus.mediaUnavailable,
      );
      expect(
        (await harness.coordinator.discard('cand_a')).status,
        ResolutionStatus.resolved,
      );
    });

    test(
      'a complete record whose file is gone is not accepted or retained',
      () async {
        final CoordinatorHarness harness = await CoordinatorHarness.create();
        addTearDown(harness.dispose);
        final StoredMedia media = await seedMedia(harness);
        final RequestRecord request = pendingRequest('req_a');
        await harness.seed(
          requests: <RequestRecord>[request],
          candidates: <CandidateRecord>[candidateFor(request, media: media)],
        );
        await harness.restart();
        await mediaFile(harness, media).delete();

        expect(
          (await harness.coordinator.accept(
            'cand_a',
            requestId: 'req_a',
          )).status,
          ResolutionStatus.mediaUnavailable,
        );
        expect(
          (await harness.coordinator.retain('cand_a')).status,
          ResolutionStatus.mediaUnavailable,
        );
        expect(
          (await harness.readJournal()).candidateById('cand_a')!.resolution,
          CandidateResolution.unresolved,
        );
        expect(
          (await harness.coordinator.discard('cand_a')).status,
          ResolutionStatus.resolved,
        );
      },
    );

    test(
      'a consumed copy is already resolved, a never-completed one is not',
      () async {
        final CoordinatorHarness harness = await CoordinatorHarness.create();
        addTearDown(harness.dispose);
        final StoredMedia media = await seedMedia(harness);
        await harness.seed(
          candidates: <CandidateRecord>[
            candidateFor(
              pendingRequest('req_a'),
              media: media,
              resolution: CandidateResolution.retained,
            ),
          ],
        );
        await harness.restart();

        expect(
          (await harness.coordinator.retain('cand_a')).status,
          ResolutionStatus.alreadyResolved,
        );
        expect(
          (await harness.coordinator.accept(
            'cand_a',
            requestId: 'req_a',
          )).status,
          ResolutionStatus.alreadyResolved,
        );
      },
    );

    test('a copy that cannot be read is not accepted', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart();
      final File file = mediaFile(harness, media);
      final bool denied = await denyRead(file);
      addTearDown(() => restoreRead(file));
      if (!denied) {
        markTestSkipped('read permission cannot be denied on this host');
        return;
      }

      // Metadata matches, but the bytes cannot be read.
      expect(await harness.media.exists(media), isTrue);
      await expectLater(
        harness.coordinator.readMedia(media),
        throwsA(isA<MediaAccessException>()),
      );

      final ResolutionResult result = await harness.coordinator.accept(
        'cand_a',
        requestId: 'req_a',
      );

      expect(result.status, ResolutionStatus.mediaUnavailable);
      JournalState state = await harness.readJournal();
      expect(state.requestById('req_a')!.status, RequestStatus.pending);
      expect(
        state.candidateById('cand_a')!.resolution,
        CandidateResolution.unresolved,
      );
      expect((await harness.inventory()).committed, contains(media));

      // A reconstructed owner sees the same refusal while the denial lasts.
      await harness.restart();
      expect(
        (await harness.coordinator.retain('cand_a')).status,
        ResolutionStatus.mediaUnavailable,
      );

      // Restoring readability allows the normal resolution, once.
      await restoreRead(file);
      expect(
        (await harness.coordinator.accept('cand_a', requestId: 'req_a')).status,
        ResolutionStatus.resolved,
      );
      expect(
        (await harness.coordinator.accept('cand_a', requestId: 'req_a')).status,
        ResolutionStatus.alreadyResolved,
      );
    });

    test('a copy that cannot be read can still be discarded', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart();
      final File file = mediaFile(harness, media);
      final bool denied = await denyRead(file);
      addTearDown(() => restoreRead(file));
      if (!denied) {
        markTestSkipped('read permission cannot be denied on this host');
        return;
      }

      expect(
        (await harness.coordinator.retain('cand_a')).status,
        ResolutionStatus.mediaUnavailable,
      );
      expect(
        (await harness.coordinator.discard('cand_a')).status,
        ResolutionStatus.resolved,
      );
      await expectLater(
        harness.coordinator.readMedia(media),
        throwsA(isA<MediaAccessException>()),
      );
    });

    test('retain keeps a readable copy and stays idempotent', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart();

      final ResolutionResult retained = await harness.coordinator.retain(
        'cand_a',
      );

      expect(retained.status, ResolutionStatus.resolved);
      expect(retained.media, media);
      expect(await harness.coordinator.readMedia(media), isNotEmpty);
      expect(
        (await harness.coordinator.retain('cand_a')).status,
        ResolutionStatus.alreadyResolved,
      );
      expect(
        (await harness.coordinator.discard('cand_a')).status,
        ResolutionStatus.alreadyResolved,
      );
      expect(await harness.coordinator.readMedia(media), isNotEmpty);
    });
  });

  group('cleanup', () {
    test('keeps pending and unresolved records', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(
        requests: <RequestRecord>[pendingRequest('req_live')],
        candidates: <CandidateRecord>[orphanCandidate('cand_live')],
      );
      await harness.restart();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.removedRequestIds, isEmpty);
      expect(report.removedCandidateIds, isEmpty);
      final JournalState state = await harness.readJournal();
      expect(state.pendingRequest, isNotNull);
      expect(state.unresolvedCandidate, isNotNull);
    });

    test('removes resolved tombstones only after retention', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
      );
      addTearDown(harness.dispose);
      await harness.seed(
        candidates: <CandidateRecord>[
          CandidateRecord(
            id: 'cand_old',
            recoveredAt: now.subtract(const Duration(days: 9)),
            outcome: CandidateOutcome.orphaned,
            copyState: CopyState.failed,
            resolution: CandidateResolution.discarded,
            resolvedAt: now.subtract(const Duration(days: 8)),
          ),
          CandidateRecord(
            id: 'cand_recent',
            recoveredAt: now.subtract(const Duration(days: 2)),
            outcome: CandidateOutcome.orphaned,
            copyState: CopyState.failed,
            resolution: CandidateResolution.discarded,
            resolvedAt: now.subtract(const Duration(days: 1)),
          ),
        ],
      );
      await harness.restart();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.removedCandidateIds, <String>['cand_old']);
      final JournalState state = await harness.readJournal();
      expect(state.candidateById('cand_old'), isNull);
      expect(state.candidateById('cand_recent'), isNotNull);
    });

    test('deletes owned media before removing a resolved tombstone', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = acceptedRequest(
        'req_a',
        requestedAt: now.subtract(const Duration(days: 9)),
        closedAt: now.subtract(const Duration(days: 8)),
      );
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[
          candidateFor(
            request,
            media: media,
            resolution: CandidateResolution.accepted,
            resolvedAt: now.subtract(const Duration(days: 8)),
          ),
        ],
      );
      await harness.restart();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.removedCandidateIds, <String>['cand_a']);
      expect(report.removedRequestIds, contains('req_a'));
      expect(report.removedMediaCount, 1);
      expect((await harness.inventory()).committed, isEmpty);
      expect((await harness.readJournal()).candidates, isEmpty);
    });

    test('keeps a tombstone when media cleanup fails', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = acceptedRequest(
        'req_a',
        requestedAt: now.subtract(const Duration(days: 9)),
        closedAt: now.subtract(const Duration(days: 8)),
      );
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[
          candidateFor(
            request,
            media: media,
            resolution: CandidateResolution.accepted,
            resolvedAt: now.subtract(const Duration(days: 8)),
          ),
        ],
      );
      await harness.restart(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      harness.recordingMedia!.forcedDeleteOutcome = MediaCleanupOutcome.failed;

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.mediaCleanupFailedCandidateIds, <String>['cand_a']);
      expect((await harness.readJournal()).candidateById('cand_a'), isNotNull);
      expect((await harness.inventory()).committed, contains(media));
    });

    test('never deletes retained media', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      await harness.seed(
        candidates: <CandidateRecord>[
          CandidateRecord(
            id: 'cand_retained',
            recoveredAt: now.subtract(const Duration(days: 9)),
            outcome: CandidateOutcome.orphaned,
            copyState: CopyState.complete,
            media: media,
            resolution: CandidateResolution.retained,
            resolvedAt: now.subtract(const Duration(days: 8)),
          ),
        ],
      );
      await harness.restart();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.removedCandidateIds, <String>['cand_retained']);
      expect((await harness.readJournal()).candidates, isEmpty);
      expect((await harness.inventory()).committed, contains(media));
    });

    test('reports unreferenced media without deleting it', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);

      final CleanupReport first = await harness.coordinator.cleanup();
      final CleanupReport second = await harness.coordinator.cleanup();

      expect(first.unreferencedMedia, contains(media));
      expect(second.unreferencedMedia, contains(media));
      expect((await harness.inventory()).committed, contains(media));
    });

    test('never deletes referenced media', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      await harness.seed(
        candidates: <CandidateRecord>[
          CandidateRecord(
            id: 'cand_live',
            recoveredAt: DateTime.utc(2026, 12, 20, 12, 30),
            outcome: CandidateOutcome.orphaned,
            copyState: CopyState.complete,
            media: media,
          ),
        ],
      );
      await harness.restart();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.unreferencedMedia, isEmpty);
      expect((await harness.inventory()).committed, contains(media));
    });

    test('reports missing referenced media', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia missing = StoredMedia(
        relativePath: 'objects/${'a' * 32}.media',
        length: 4,
      );
      await harness.seed(
        candidates: <CandidateRecord>[
          CandidateRecord(
            id: 'cand_missing',
            recoveredAt: DateTime.utc(2026, 12, 20, 12, 30),
            outcome: CandidateOutcome.orphaned,
            copyState: CopyState.complete,
            media: missing,
          ),
        ],
      );
      await harness.restart();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.missingMediaCandidateIds, <String>['cand_missing']);
      expect(report.incompleteCopyCandidateIds, isEmpty);
    });

    test('reports incomplete copies', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(
        candidates: <CandidateRecord>[orphanCandidate('cand_failed')],
      );
      await harness.restart();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.incompleteCopyCandidateIds, <String>['cand_failed']);
      expect(report.missingMediaCandidateIds, isEmpty);
    });

    test('reports incomplete media entries', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final Directory incoming = Directory(
        joinPath(harness.mediaRoot.path, kMediaIncomingDirectoryName),
      );
      await incoming.create(recursive: true);
      await File(joinPath(incoming.path, '${'b' * 32}$kMediaTempFileSuffix'))
          .writeAsBytes(<int>[1, 2, 3]);

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.incompleteMediaEntries, 1);
    });

    test('removes an expired pending request only on request', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
      );
      addTearDown(harness.dispose);
      await harness.seed(
        requests: <RequestRecord>[
          pendingRequest(
            'req_old',
            requestedAt: now.subtract(const Duration(hours: 2)),
            ttl: const Duration(hours: 1),
          ),
        ],
      );
      await harness.restart();

      expect((await harness.coordinator.cleanup()).removedRequestIds, isEmpty);

      final CleanupReport report = await harness.coordinator.cleanup(
        deleteExpiredRequests: true,
      );
      expect(report.removedRequestIds, <String>['req_old']);
    });

    test('keeps an expired request that a candidate references', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
      );
      addTearDown(harness.dispose);
      final RequestRecord request = pendingRequest(
        'req_old',
        requestedAt: now.subtract(const Duration(hours: 2)),
        ttl: const Duration(hours: 1),
      );
      final CandidateContext context = CandidateContext(
        requestId: request.id,
        context: request.context,
        requestedAt: request.requestedAt,
        expiresAt: request.expiresAt,
      );
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[
          CandidateRecord(
            id: 'cand_expired',
            recoveredAt: now,
            outcome: CandidateOutcome.expired,
            contexts: <CandidateContext>[context],
            copyState: CopyState.failed,
          ),
        ],
      );
      await harness.restart();

      final CleanupReport report = await harness.coordinator.cleanup(
        deleteExpiredRequests: true,
      );

      expect(report.removedRequestIds, isEmpty);
      expect((await harness.readJournal()).requestById('req_old'), isNotNull);
    });

    test('a degraded journal blocks destructive cleanup', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = acceptedRequest(
        'req_a',
        requestedAt: now.subtract(const Duration(days: 9)),
        closedAt: now.subtract(const Duration(days: 8)),
      );
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[
          candidateFor(
            request,
            media: media,
            resolution: CandidateResolution.accepted,
            resolvedAt: now.subtract(const Duration(days: 8)),
          ),
        ],
      );
      final File primary = File(
        joinPath(harness.journalRoot.path, kJournalFileName),
      );
      await primary.copy(
        joinPath(harness.journalRoot.path, kJournalBackupFileName),
      );
      await primary.delete();
      await harness.restart();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.journalWritable, isFalse);
      expect(report.removedCandidateIds, isEmpty);
      expect((await harness.inventory()).committed, contains(media));
      expect(harness.coordinator.journalHealth, JournalHealth.degraded);
    });

    test('explicit backup recovery re-checks replayed records', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed(
        candidates: <CandidateRecord>[orphanCandidate('cand_old')],
      );
      final File primary = File(
        joinPath(harness.journalRoot.path, kJournalFileName),
      );
      await primary.copy(
        joinPath(harness.journalRoot.path, kJournalBackupFileName),
      );
      await primary.delete();
      await harness.restart();
      expect(harness.coordinator.journalHealth, JournalHealth.degraded);

      await harness.coordinator.recoverJournalFromBackup();

      expect(harness.coordinator.journalHealth, JournalHealth.healthy);
      expect(
        (await harness.readJournal()).candidateById('cand_old'),
        isNotNull,
      );
    });

    test('removes a discarded request tombstone after retention', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
      );
      addTearDown(harness.dispose);
      await harness.seed(
        requests: <RequestRecord>[
          RequestRecord(
            id: 'req_discarded',
            source: PickSource.gallery,
            context: PickContext(key: 'draft/discarded'),
            requestedAt: now.subtract(const Duration(days: 9)),
            expiresAt: now.subtract(const Duration(days: 8)),
            status: RequestStatus.discarded,
            closedAt: now.subtract(const Duration(days: 8)),
          ),
        ],
      );
      await harness.restart();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.removedRequestIds, <String>['req_discarded']);
    });
  });

  group('failure boundaries', () {
    test('a journal fault at every phase never launches the picker', () async {
      for (final JournalWritePhase phase in JournalWritePhase.values) {
        final CoordinatorHarness harness = await CoordinatorHarness.create();
        addTearDown(harness.dispose);
        // A committed generation makes the backup phases reachable.
        await harness.seed();
        await harness.restart(
          journalFaults: (JournalWritePhase current) {
            if (current == phase) {
              throw const FileSystemException('injected');
            }
          },
        );

        await expectLater(
          harness.coordinator.pickImage(
            source: PickSource.camera,
            context: PickContext(key: 'draft/x'),
          ),
          throwsA(isA<RecoveryPersistenceException>()),
          reason: phase.name,
        );
        expect(harness.adapter.pickCalls, 0, reason: phase.name);

        final JournalState state = await harness.readJournal();
        if (phase == JournalWritePhase.afterPrimaryReplace) {
          // The rename is durable even though the caller saw an error.
          expect(state.pendingRequest, isNotNull, reason: phase.name);
        } else {
          expect(state.requests, isEmpty, reason: phase.name);
        }
      }
    });

    test('accept never deletes media before a durable decision', () async {
      for (final JournalWritePhase phase in JournalWritePhase.values) {
        final CoordinatorHarness harness = await CoordinatorHarness.create();
        addTearDown(harness.dispose);
        final StoredMedia media = await seedMedia(harness);
        final RequestRecord request = pendingRequest('req_a');
        await harness.seed(
          requests: <RequestRecord>[request],
          candidates: <CandidateRecord>[candidateFor(request, media: media)],
        );
        await harness.restart(
          journalFaults: (JournalWritePhase current) {
            if (current == phase) {
              throw const FileSystemException('injected');
            }
          },
        );

        Object? error;
        try {
          await harness.coordinator.accept('cand_a', requestId: 'req_a');
        } catch (caught) {
          error = caught;
        }

        expect(error, isNotNull, reason: phase.name);
        expect(
          (await harness.inventory()).committed,
          contains(media),
          reason: phase.name,
        );
        final CandidateRecord record = (await harness.readJournal())
            .candidateById('cand_a')!;
        if (phase == JournalWritePhase.afterPrimaryReplace) {
          expect(
            record.resolution,
            CandidateResolution.accepted,
            reason: phase.name,
          );
        } else {
          expect(
            record.resolution,
            CandidateResolution.unresolved,
            reason: phase.name,
          );
        }
      }
    });

    test('a media fault after the commit leaves an orphan copy', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        mediaFaults: throwOnMediaPhase(MediaPhase.afterCommit),
      );
      addTearDown(harness.dispose);
      final File source = await harness.source('photo.jpg');
      harness.adapter.lostResults.add(lostImage(source.path));

      final RecoveryReport report = await harness.coordinator.recoverLostData();

      expect(report.newCandidates.single.copyState, CopyState.failed);
      expect(report.newCandidates.single.media, isNull);
      expect((await harness.inventory()).committed, hasLength(1));
    });
  });

  group('defaults and defensive branches', () {
    test(
      'the default constructor owns separate journal and media roots',
      () async {
        final Directory sandbox = await Directory.systemTemp.createTemp(
          'picker_recovery_default_',
        );
        addTearDown(() => sandbox.delete(recursive: true));
        final FakePickerAdapter adapter = FakePickerAdapter();
        final RecoveryCoordinator coordinator = RecoveryCoordinator(
          directory: sandbox,
          adapter: adapter,
        );
        addTearDown(coordinator.close);

        await coordinator.initialize();
        adapter.pickResults.add('/cache/photo.jpg');
        final PickOutcome outcome = await coordinator.pickImage(
          source: PickSource.camera,
          context: PickContext(key: 'draft/x'),
        );

        expect(outcome, isA<PickCompleted>());
        expect(
          await Directory(joinPath(sandbox.path, 'journal')).exists(),
          isTrue,
        );
      },
    );

    test('a future backup generation refuses a pick write', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      await harness.seed();
      await harness.restart();
      await File(joinPath(harness.journalRoot.path, kJournalBackupFileName))
          .writeAsString('{"schemaVersion": 99}', flush: true);

      await expectLater(
        harness.coordinator.pickImage(
          source: PickSource.camera,
          context: PickContext(key: 'draft/x'),
        ),
        throwsA(isA<RecoveryPersistenceException>()),
      );
      expect(harness.adapter.pickCalls, 0);
    });

    test('accept works for a context whose request was cleaned up', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_gone');
      await harness.seed(
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart();

      final ResolutionResult result = await harness.coordinator.accept(
        'cand_a',
        requestId: 'req_gone',
      );

      expect(result.status, ResolutionStatus.resolved);
      final JournalState state = await harness.readJournal();
      expect(
        state.candidateById('cand_a')!.resolution,
        CandidateResolution.accepted,
      );
      expect(state.requestById('req_gone'), isNull);
    });

    test(
      'cleanup keeps an abandoned barrier while a newer request pends',
      () async {
        final DateTime now = DateTime.utc(2026, 12, 20, 12);
        final CoordinatorHarness harness = await CoordinatorHarness.create(
          now: now,
        );
        addTearDown(harness.dispose);
        await harness.seed(
          requests: <RequestRecord>[
            abandonedRequest(
              'req_barrier',
              requestedAt: now.subtract(const Duration(hours: 25)),
              closedAt: now.subtract(const Duration(hours: 24)),
            ),
            pendingRequest(
              'req_new',
              requestedAt: now.subtract(const Duration(hours: 2)),
            ),
          ],
        );
        await harness.restart();

        final CleanupReport report = await harness.coordinator.cleanup(
          deleteExpiredRequests: true,
        );

        expect(report.removedRequestIds, isNot(contains('req_barrier')));
        expect(
          (await harness.readJournal()).requestById('req_barrier'),
          isNotNull,
        );
      },
    );

    test('a cleanup that cannot be persisted is reported', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
      );
      addTearDown(harness.dispose);
      await harness.seed(
        candidates: <CandidateRecord>[
          CandidateRecord(
            id: 'cand_old',
            recoveredAt: now.subtract(const Duration(days: 9)),
            outcome: CandidateOutcome.orphaned,
            copyState: CopyState.failed,
            resolution: CandidateResolution.discarded,
            resolvedAt: now.subtract(const Duration(days: 8)),
          ),
        ],
      );
      await harness.restart(journalFaults: throwOnUpdate(0));

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.removedCandidateIds, isEmpty);
      expect(report.errors, isNotEmpty);
      expect(
        (await harness.readJournal()).candidateById('cand_old'),
        isNotNull,
      );
      expect(report.toString(), contains('CleanupReport'));
    });

    test('an unreadable inventory is reported without deleting', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      harness.recordingMedia!.inventoryError = const MediaInventoryException();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.errors, isNotEmpty);
      expect(report.unreferencedMedia, isEmpty);
    });

    test('an untrusted media reference is reported as missing', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      final StoredMedia media = StoredMedia(
        relativePath: 'objects/${'c' * 32}.media',
        length: 4,
      );
      await harness.seed(
        candidates: <CandidateRecord>[
          CandidateRecord(
            id: 'cand_live',
            recoveredAt: DateTime.utc(2026, 12, 20, 12, 30),
            outcome: CandidateOutcome.orphaned,
            copyState: CopyState.complete,
            media: media,
          ),
        ],
      );
      await harness.restart(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      harness.recordingMedia!.existsError = const MediaReferenceException();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.missingMediaCandidateIds, <String>['cand_live']);
    });

    test('a media delete error keeps a resolved tombstone', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = acceptedRequest(
        'req_a',
        requestedAt: now.subtract(const Duration(days: 9)),
        closedAt: now.subtract(const Duration(days: 8)),
      );
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[
          candidateFor(
            request,
            media: media,
            resolution: CandidateResolution.accepted,
            resolvedAt: now.subtract(const Duration(days: 8)),
          ),
        ],
      );
      await harness.restart(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      harness.recordingMedia!.deleteError = const MediaPersistenceException();

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.mediaCleanupFailedCandidateIds, <String>['cand_a']);
      expect((await harness.readJournal()).candidateById('cand_a'), isNotNull);
    });

    test('an accept cleanup error keeps the media reference', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      harness.recordingMedia!.deleteError = const MediaPersistenceException();

      final ResolutionResult result = await harness.coordinator.accept(
        'cand_a',
        requestId: 'req_a',
      );

      expect(result.status, ResolutionStatus.mediaCleanupFailed);
      expect(result.media, media);
    });

    test(
      'a typed journal failure during pick completion keeps the outcome',
      () async {
        final CoordinatorHarness harness = await CoordinatorHarness.create(
          wrapJournal: (JournalStore inner) => FaultyJournalStore(inner),
        );
        addTearDown(harness.dispose);
        harness.faultyJournal!
          ..updateError = const journal.JournalPersistenceException('injected')
          ..failUpdateIndex = 1;
        harness.adapter.pickResults.add('/cache/photo.jpg');

        final PickOutcome outcome = await harness.coordinator.pickImage(
          source: PickSource.camera,
          context: PickContext(key: 'draft/x'),
        );

        expect(outcome, isA<PickCompleted>());
        expect(harness.coordinator.persistenceDegraded, isTrue);
        expect((await harness.readJournal()).pendingRequest, isNotNull);
      },
    );

    test(
      'a typed journal failure while recording a candidate keeps media',
      () async {
        final CoordinatorHarness harness = await CoordinatorHarness.create(
          wrapJournal: (JournalStore inner) => FaultyJournalStore(inner),
        );
        addTearDown(harness.dispose);
        final File source = await harness.source('photo.jpg');
        harness.faultyJournal!
          ..updateError = const journal.JournalPersistenceException('injected')
          ..failUpdateIndex = 0;
        harness.adapter.lostResults.add(lostImage(source.path));

        final RecoveryReport report = await harness.coordinator
            .recoverLostData();

        expect(report.persistenceDegraded, isTrue);
        expect(report.newCandidates.single.copyState, CopyState.complete);
        expect((await harness.inventory()).committed, hasLength(1));
      },
    );

    test(
      'a typed journal failure after the copy keeps media visible',
      () async {
        final CoordinatorHarness harness = await CoordinatorHarness.create(
          wrapJournal: (JournalStore inner) => FaultyJournalStore(inner),
        );
        addTearDown(harness.dispose);
        final File source = await harness.source('photo.jpg');
        harness.faultyJournal!
          ..updateError = const journal.JournalPersistenceException('injected')
          ..failUpdateIndex = 1;
        harness.adapter.lostResults.add(lostImage(source.path));

        final RecoveryReport report = await harness.coordinator
            .recoverLostData();

        expect(report.newCandidates.single.copyState, CopyState.complete);
        expect(
          (await harness.readJournal()).candidates.single.copyState,
          CopyState.pending,
        );
        expect((await harness.inventory()).committed, hasLength(1));
      },
    );

    test('a typed journal failure during accept keeps the media', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart(
        wrapJournal: (JournalStore inner) => FaultyJournalStore(inner),
      );
      harness.faultyJournal!.updateError =
          const journal.JournalPersistenceException('injected');

      await expectLater(
        harness.coordinator.accept('cand_a', requestId: 'req_a'),
        throwsA(isA<RecoveryPersistenceException>()),
      );
      expect((await harness.inventory()).committed, contains(media));
    });

    test('a journal that becomes degraded during accept is reported', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create();
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart(
        wrapJournal: (JournalStore inner) => FaultyJournalStore(inner),
      );
      harness.faultyJournal!.updateError =
          const journal.JournalRecoveryRequiredException();

      await expectLater(
        harness.coordinator.accept('cand_a', requestId: 'req_a'),
        throwsA(isA<RecoveryUnavailableException>()),
      );
    });

    test('an unusable media identity is a public storage error', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        initialize: false,
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      harness.recordingMedia!.ownershipError = const MediaRootException();

      await expectLater(
        harness.coordinator.initialize(),
        throwsA(
          isA<RecoveryStorageException>().having(
            (RecoveryStorageException error) => error.reason,
            'reason',
            RecoveryStorageFailure.unavailable,
          ),
        ),
      );
    });

    test(
      'a failed explicit backup recovery is a public storage error',
      () async {
        final CoordinatorHarness harness = await CoordinatorHarness.create(
          wrapJournal: (JournalStore inner) => FaultyJournalStore(inner),
        );
        addTearDown(harness.dispose);
        harness.faultyJournal!.recoverError =
            const journal.UnsupportedJournalVersionException(
              foundVersion: 99,
              supportedVersion: 1,
            );

        await expectLater(
          harness.coordinator.recoverJournalFromBackup(),
          throwsA(
            isA<RecoveryStorageException>().having(
              (RecoveryStorageException error) => error.reason,
              'reason',
              RecoveryStorageFailure.unsupportedVersion,
            ),
          ),
        );
      },
    );

    test('unreferenced media is never passed to the media store', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.unreferencedMedia, contains(media));
      expect(harness.recordingMedia!.deleteCalls, 0);
      expect((await harness.inventory()).committed, contains(media));
    });
  });

  group('media ownership across cleanup and restart', () {
    test(
      'retained media survives tombstone expiry and later cleanups',
      () async {
        final DateTime now = DateTime.utc(2026, 12, 20, 12);
        final CoordinatorHarness harness = await CoordinatorHarness.create(
          now: now,
        );
        addTearDown(harness.dispose);
        final StoredMedia media = await seedMedia(
          harness,
          bytes: <int>[9, 8, 7, 6],
        );
        await harness.seed(
          candidates: <CandidateRecord>[
            CandidateRecord(
              id: 'cand_retained',
              recoveredAt: now.subtract(const Duration(days: 9)),
              outcome: CandidateOutcome.orphaned,
              copyState: CopyState.complete,
              media: media,
              resolution: CandidateResolution.retained,
              resolvedAt: now.subtract(const Duration(days: 8)),
            ),
          ],
        );
        await harness.restart();

        final CleanupReport first = await harness.coordinator.cleanup();
        expect(first.removedCandidateIds, <String>['cand_retained']);
        expect(await harness.coordinator.readMedia(media), <int>[9, 8, 7, 6]);
        expect(await mediaFile(harness, media).readAsBytes(), <int>[
          9,
          8,
          7,
          6,
        ]);

        await harness.restart();
        final CleanupReport second = await harness.coordinator.cleanup();
        final CleanupReport third = await harness.coordinator.cleanup();
        expect(second.unreferencedMedia, contains(media));
        expect(third.unreferencedMedia, contains(media));
        expect(await harness.coordinator.readMedia(media), <int>[9, 8, 7, 6]);
        expect(await mediaFile(harness, media).readAsBytes(), <int>[
          9,
          8,
          7,
          6,
        ]);

        await harness.restart();
        expect(await harness.coordinator.readMedia(media), <int>[9, 8, 7, 6]);
        expect(await mediaFile(harness, media).readAsBytes(), <int>[
          9,
          8,
          7,
          6,
        ]);
      },
    );

    test('unpersisted append media is referenced before restart', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        journalFaults: throwOnUpdate(0),
      );
      addTearDown(harness.dispose);
      final File source = await harness.source('photo.jpg');
      harness.adapter.lostResults.add(lostImage(source.path));

      final RecoveryReport report = await harness.coordinator.recoverLostData();
      final StoredMedia media = report.newCandidates.single.media!;

      final CleanupReport before = await harness.coordinator.cleanup();
      expect(before.unreferencedMedia, isNot(contains(media)));
      expect(
        await harness.coordinator.readMedia(media),
        await source.readAsBytes(),
      );
      expect(
        await mediaFile(harness, media).readAsBytes(),
        await source.readAsBytes(),
      );

      await harness.restart();
      final CleanupReport after = await harness.coordinator.cleanup();
      expect(after.unreferencedMedia, contains(media));
      expect(
        await mediaFile(harness, media).readAsBytes(),
        await source.readAsBytes(),
      );
    });

    test('unpersisted replace media is referenced before restart', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        journalFaults: throwOnUpdate(1),
      );
      addTearDown(harness.dispose);
      final File source = await harness.source('photo.jpg');
      harness.adapter.lostResults.add(lostImage(source.path));

      final RecoveryReport report = await harness.coordinator.recoverLostData();
      final StoredMedia media = report.newCandidates.single.media!;
      final String candidateId = report.newCandidates.single.id;

      final CleanupReport before = await harness.coordinator.cleanup();
      expect(before.unreferencedMedia, isNot(contains(media)));
      expect(
        await harness.coordinator.readMedia(media),
        await source.readAsBytes(),
      );
      expect(
        await mediaFile(harness, media).readAsBytes(),
        await source.readAsBytes(),
      );

      await harness.restart();
      final CleanupReport after = await harness.coordinator.cleanup();
      expect(after.unreferencedMedia, contains(media));
      expect(after.incompleteCopyCandidateIds, contains(candidateId));
      expect(
        await mediaFile(harness, media).readAsBytes(),
        await source.readAsBytes(),
      );
    });

    test(
      'a commit fault before the reference is reported, not attached',
      () async {
        final CoordinatorHarness harness = await CoordinatorHarness.create(
          mediaFaults: throwOnMediaPhase(MediaPhase.afterCommit),
        );
        addTearDown(harness.dispose);
        final File source = await harness.source('photo.jpg');
        harness.adapter.lostResults.add(lostImage(source.path));

        final RecoveryReport report = await harness.coordinator
            .recoverLostData();
        expect(report.newCandidates.single.media, isNull);

        final CleanupReport cleanup = await harness.coordinator.cleanup();
        expect(cleanup.unreferencedMedia, hasLength(1));
        final StoredMedia orphan = cleanup.unreferencedMedia.single;
        expect(
          await mediaFile(harness, orphan).readAsBytes(),
          await source.readAsBytes(),
        );
        expect((await harness.readJournal()).candidates.single.media, isNull);
      },
    );

    test('retain is the keep operation across cleanup and expiry', () async {
      final DateTime now = DateTime.utc(2026, 12, 20, 12);
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        now: now,
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart();

      final ResolutionResult result = await harness.coordinator.retain(
        'cand_a',
      );
      expect(result.media, media);
      expect(await mediaFile(harness, media).exists(), isTrue);

      await harness.coordinator.cleanup();
      expect(await mediaFile(harness, media).exists(), isTrue);

      harness.clock.advance(const Duration(days: 8));
      await harness.restart();
      await harness.coordinator.cleanup();
      expect(await mediaFile(harness, media).exists(), isTrue);
    });

    test('a failed resolution cleanup is retried once by cleanup', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      final RequestRecord request = pendingRequest('req_a');
      await harness.seed(
        requests: <RequestRecord>[request],
        candidates: <CandidateRecord>[candidateFor(request, media: media)],
      );
      await harness.restart(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      harness.recordingMedia!.forcedDeleteOutcome = MediaCleanupOutcome.failed;

      final ResolutionResult first = await harness.coordinator.accept(
        'cand_a',
        requestId: 'req_a',
      );
      expect(first.status, ResolutionStatus.mediaCleanupFailed);
      expect(harness.recordingMedia!.deleteCalls, 1);

      final ResolutionResult repeated = await harness.coordinator.accept(
        'cand_a',
        requestId: 'req_a',
      );
      expect(repeated.status, ResolutionStatus.alreadyResolved);
      expect(harness.recordingMedia!.deleteCalls, 1);

      harness.recordingMedia!.forcedDeleteOutcome = null;
      final CleanupReport retried = await harness.coordinator.cleanup();
      expect(retried.removedMediaCount, 1);
      expect((await harness.inventory()).committed, isEmpty);

      final CleanupReport idle = await harness.coordinator.cleanup();
      expect(idle.removedMediaCount, 0);
    });

    test('a refused cleanup is reported separately from a failure', () async {
      final CoordinatorHarness harness = await CoordinatorHarness.create(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      addTearDown(harness.dispose);
      final StoredMedia media = await seedMedia(harness);
      await harness.seed(
        candidates: <CandidateRecord>[
          CandidateRecord(
            id: 'cand_resolved',
            recoveredAt: DateTime.utc(2026, 12, 20, 12),
            outcome: CandidateOutcome.orphaned,
            copyState: CopyState.complete,
            media: media,
            resolution: CandidateResolution.discarded,
            resolvedAt: DateTime.utc(2026, 12, 20, 12, 30),
          ),
        ],
      );
      await harness.restart(
        wrapMedia: (MediaStore inner) => RecordingMediaStore(inner),
      );
      harness.recordingMedia!.forcedDeleteOutcome = MediaCleanupOutcome.refused;

      final CleanupReport report = await harness.coordinator.cleanup();

      expect(report.mediaCleanupRefusedCandidateIds, <String>['cand_resolved']);
      expect(report.mediaCleanupFailedCandidateIds, isEmpty);
    });
  });
}
