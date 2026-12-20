import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';

final DateTime _requestedAt = DateTime.utc(2026, 1, 1, 10);
final DateTime _expiresAt = DateTime.utc(2026, 1, 2, 10);
final DateTime _activeAt = DateTime.utc(2026, 1, 1, 12);
final DateTime _expiredAt = DateTime.utc(2026, 1, 3);

PickContext _pickContext({
  String key = 'draft-1/receipt',
  Map<String, Object?> metadata = const <String, Object?>{},
}) => PickContext(key: key, metadata: metadata);

CandidateContext _candidateContext({
  String requestId = 'request-1',
  String key = 'draft-1/receipt',
  DateTime? requestedAt,
  DateTime? expiresAt,
  Map<String, Object?> metadata = const <String, Object?>{},
}) => CandidateContext(
  requestId: requestId,
  context: _pickContext(key: key, metadata: metadata),
  requestedAt: requestedAt ?? _requestedAt,
  expiresAt: expiresAt ?? _expiresAt,
);

CandidateContext _alreadyExpiredContext({String requestId = 'request-old'}) =>
    _candidateContext(
      requestId: requestId,
      requestedAt: DateTime.utc(2025, 12, 1),
      expiresAt: DateTime.utc(2025, 12, 2),
    );

RecoveredCandidate _candidate({
  required DateTime recoveredAt,
  required CandidateOutcome outcome,
  List<CandidateContext> candidateContexts = const <CandidateContext>[],
  StoredMedia? media,
  CopyState? copyState,
}) => RecoveredCandidate(
  id: 'candidate-1',
  recoveredAt: recoveredAt,
  outcome: outcome,
  candidateContexts: candidateContexts,
  media: media,
  copyState: copyState,
);

StoredMedia _media() =>
    StoredMedia(relativePath: 'candidates/one.jpg', length: 10);

void main() {
  group('CandidateContext', () {
    test('normalizes timestamps to UTC', () {
      final CandidateContext context = _candidateContext(
        requestedAt: DateTime(2026, 1, 1, 10),
        expiresAt: DateTime(2026, 1, 2, 10),
      );
      expect(context.requestedAt.isUtc, isTrue);
      expect(context.expiresAt.isUtc, isTrue);
    });

    test('rejects an expiry that is not after the request time', () {
      final DateTime requestedAt = DateTime.utc(2026, 1, 1);
      expect(
        () =>
            _candidateContext(requestedAt: requestedAt, expiresAt: requestedAt),
        throwsArgumentError,
      );
      expect(
        () => _candidateContext(
          requestedAt: requestedAt,
          expiresAt: requestedAt.subtract(const Duration(minutes: 1)),
        ),
        throwsArgumentError,
      );
    });

    test('rejects an invalid request id', () {
      expect(() => _candidateContext(requestId: ''), throwsArgumentError);
      expect(
        () =>
            _candidateContext(requestId: 'r' * (PickContext.maxKeyLength + 1)),
        throwsArgumentError,
      );
    });

    test('exposes the pick context, key and metadata', () {
      final CandidateContext context = _candidateContext(
        key: 'draft-9',
        metadata: <String, Object?>{'accountId': 'a1'},
      );
      expect(context.context.key, 'draft-9');
      expect(context.contextKey, 'draft-9');
      expect(context.metadata, <String, Object?>{'accountId': 'a1'});
    });

    test('computes age and expiry against an explicit clock', () {
      final DateTime requestedAt = DateTime.utc(2026, 1, 1, 10);
      final DateTime expiresAt = DateTime.utc(2026, 1, 1, 12);
      final CandidateContext context = _candidateContext(
        requestedAt: requestedAt,
        expiresAt: expiresAt,
      );

      expect(context.ageAt(requestedAt), Duration.zero);
      expect(
        context.ageAt(requestedAt.add(const Duration(minutes: 90))),
        const Duration(minutes: 90),
      );
      expect(context.isExpiredAt(requestedAt), isFalse);
      expect(
        context.isExpiredAt(expiresAt.subtract(const Duration(seconds: 1))),
        isFalse,
      );
      expect(context.isExpiredAt(expiresAt), isTrue);
      expect(
        context.isExpiredAt(expiresAt.add(const Duration(days: 1))),
        isTrue,
      );
    });

    test('clamps age to zero when the clock is before the request', () {
      final CandidateContext context = _candidateContext(
        requestedAt: DateTime.utc(2026, 1, 1, 10),
      );
      expect(context.ageAt(DateTime.utc(2026, 1, 1, 9)), Duration.zero);
    });

    test('compares by value', () {
      expect(_candidateContext(), _candidateContext());
      expect(_candidateContext().hashCode, _candidateContext().hashCode);
      expect(_candidateContext(), isNot(_candidateContext(requestId: 'other')));
    });

    test('does not include metadata values in toString', () {
      const String secret = 'super-secret-token';
      final CandidateContext context = _candidateContext(
        metadata: <String, Object?>{'token': secret},
      );
      expect(context.toString(), isNot(contains(secret)));
    });
  });

  group('RecoveredCandidate', () {
    test('normalizes the recovery time to UTC', () {
      final RecoveredCandidate candidate = RecoveredCandidate(
        id: 'candidate-1',
        recoveredAt: DateTime(2026, 1, 1),
        outcome: CandidateOutcome.orphaned,
        copyState: CopyState.pending,
      );
      expect(candidate.recoveredAt.isUtc, isTrue);
    });

    test('rejects an invalid id', () {
      expect(
        () => RecoveredCandidate(
          id: '',
          recoveredAt: DateTime.utc(2026),
          outcome: CandidateOutcome.orphaned,
        ),
        throwsArgumentError,
      );
    });

    test('allows exactly one context for a candidate', () {
      final CandidateContext context = _candidateContext();
      final RecoveredCandidate candidate = RecoveredCandidate(
        id: 'candidate-1',
        recoveredAt: _activeAt,
        outcome: CandidateOutcome.candidate,
        candidateContexts: <CandidateContext>[context],
        copyState: CopyState.pending,
      );
      expect(candidate.candidateContexts, <CandidateContext>[context]);
    });

    test('rejects a candidate without exactly one context', () {
      for (final List<CandidateContext> contexts in <List<CandidateContext>>[
        <CandidateContext>[],
        <CandidateContext>[
          _candidateContext(requestId: 'request-1'),
          _candidateContext(requestId: 'request-2'),
        ],
      ]) {
        expect(
          () => RecoveredCandidate(
            id: 'candidate-1',
            recoveredAt: DateTime.utc(2026, 1, 3),
            outcome: CandidateOutcome.candidate,
            candidateContexts: contexts,
          ),
          throwsArgumentError,
        );
      }
    });

    test('requires at least two contexts for an ambiguous result', () {
      expect(
        () => RecoveredCandidate(
          id: 'candidate-1',
          recoveredAt: DateTime.utc(2026, 1, 3),
          outcome: CandidateOutcome.ambiguous,
          candidateContexts: <CandidateContext>[_candidateContext()],
        ),
        throwsArgumentError,
      );
      expect(
        () => RecoveredCandidate(
          id: 'candidate-1',
          recoveredAt: _activeAt,
          outcome: CandidateOutcome.ambiguous,
          candidateContexts: <CandidateContext>[
            _candidateContext(requestId: 'request-1'),
            _candidateContext(requestId: 'request-2'),
          ],
        ),
        returnsNormally,
      );
    });

    test('rejects contexts for orphaned, conflicting and unknown results', () {
      for (final CandidateOutcome outcome in <CandidateOutcome>[
        CandidateOutcome.orphaned,
        CandidateOutcome.conflicting,
        CandidateOutcome.unknown,
      ]) {
        expect(
          () => RecoveredCandidate(
            id: 'candidate-1',
            recoveredAt: DateTime.utc(2026, 1, 3),
            outcome: outcome,
            candidateContexts: <CandidateContext>[_candidateContext()],
            copyState: outcome == CandidateOutcome.unknown
                ? CopyState.none
                : CopyState.pending,
          ),
          throwsArgumentError,
          reason: '${outcome.name} must not carry contexts',
        );
      }
    });

    test('requires at least one context for an expired result', () {
      expect(
        () => RecoveredCandidate(
          id: 'candidate-1',
          recoveredAt: DateTime.utc(2026, 1, 3),
          outcome: CandidateOutcome.expired,
        ),
        throwsArgumentError,
      );
      expect(
        () => RecoveredCandidate(
          id: 'candidate-1',
          recoveredAt: DateTime.utc(2026, 1, 3),
          outcome: CandidateOutcome.expired,
          candidateContexts: <CandidateContext>[_candidateContext()],
        ),
        returnsNormally,
      );
    });

    test('rejects duplicate request ids in the context list', () {
      expect(
        () => RecoveredCandidate(
          id: 'candidate-1',
          recoveredAt: _activeAt,
          outcome: CandidateOutcome.ambiguous,
          candidateContexts: <CandidateContext>[
            _candidateContext(requestId: 'request-1'),
            _candidateContext(requestId: 'request-1'),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('exposes media only for a complete copy', () {
      final StoredMedia media = _media();
      expect(
        () => RecoveredCandidate(
          id: 'candidate-1',
          recoveredAt: DateTime.utc(2026, 1, 3),
          outcome: CandidateOutcome.orphaned,
          media: media,
          copyState: CopyState.pending,
        ),
        throwsArgumentError,
      );
      expect(
        () => RecoveredCandidate(
          id: 'candidate-1',
          recoveredAt: DateTime.utc(2026, 1, 3),
          outcome: CandidateOutcome.orphaned,
          copyState: CopyState.complete,
        ),
        throwsArgumentError,
      );

      final RecoveredCandidate complete = RecoveredCandidate(
        id: 'candidate-1',
        recoveredAt: DateTime.utc(2026, 1, 3),
        outcome: CandidateOutcome.orphaned,
        media: media,
        copyState: CopyState.complete,
      );
      expect(complete.media, media);
      expect(complete.copyState, CopyState.complete);
    });

    test('rejects the no-media copy state for a payload with media', () {
      expect(
        () => RecoveredCandidate(
          id: 'candidate-1',
          recoveredAt: DateTime.utc(2026, 1, 3),
          outcome: CandidateOutcome.orphaned,
          copyState: CopyState.none,
        ),
        throwsArgumentError,
      );
    });

    test('does not expose media paths in toString', () {
      final RecoveredCandidate candidate = RecoveredCandidate(
        id: 'candidate-1',
        recoveredAt: DateTime.utc(2026, 1, 3),
        outcome: CandidateOutcome.orphaned,
        media: StoredMedia(relativePath: 'candidates/secret.jpg', length: 1),
        copyState: CopyState.complete,
      );
      expect(candidate.toString(), isNot(contains('secret')));
    });

    test('uses no copy state for an upstream error record', () {
      final RecoveredCandidate unknown = RecoveredCandidate(
        id: 'candidate-1',
        recoveredAt: DateTime.utc(2026, 1, 3),
        outcome: CandidateOutcome.unknown,
      );
      expect(unknown.copyState, CopyState.none);
      expect(unknown.media, isNull);

      expect(
        () => RecoveredCandidate(
          id: 'candidate-1',
          recoveredAt: DateTime.utc(2026, 1, 3),
          outcome: CandidateOutcome.unknown,
          copyState: CopyState.pending,
        ),
        throwsArgumentError,
      );
    });

    test('copies the context list and exposes it read-only', () {
      final List<CandidateContext> contexts = <CandidateContext>[
        _candidateContext(requestId: 'request-1'),
        _candidateContext(requestId: 'request-2'),
      ];
      final RecoveredCandidate candidate = RecoveredCandidate(
        id: 'candidate-1',
        recoveredAt: _activeAt,
        outcome: CandidateOutcome.ambiguous,
        candidateContexts: contexts,
      );
      contexts.clear();
      expect(candidate.candidateContexts, hasLength(2));
      expect(() => candidate.candidateContexts.clear(), throwsUnsupportedError);
    });

    group('expiry classification', () {
      test('candidate requires one context unexpired at recoveredAt', () {
        final CandidateContext context = _candidateContext();

        expect(
          () => _candidate(
            recoveredAt: _expiresAt.subtract(const Duration(microseconds: 1)),
            outcome: CandidateOutcome.candidate,
            candidateContexts: <CandidateContext>[context],
          ),
          returnsNormally,
        );
        expect(
          () => _candidate(
            recoveredAt: _expiresAt,
            outcome: CandidateOutcome.candidate,
            candidateContexts: <CandidateContext>[context],
          ),
          throwsArgumentError,
          reason: 'expiry is inclusive at expiresAt',
        );
        expect(
          () => _candidate(
            recoveredAt: _expiresAt.add(const Duration(microseconds: 1)),
            outcome: CandidateOutcome.candidate,
            candidateContexts: <CandidateContext>[context],
          ),
          throwsArgumentError,
        );
      });

      test('expired requires every context to be expired at recoveredAt', () {
        final CandidateContext expired = _alreadyExpiredContext();

        expect(
          () => _candidate(
            recoveredAt: _expiredAt,
            outcome: CandidateOutcome.expired,
            candidateContexts: <CandidateContext>[expired],
          ),
          returnsNormally,
        );
        expect(
          () => _candidate(
            recoveredAt: _activeAt,
            outcome: CandidateOutcome.expired,
            candidateContexts: <CandidateContext>[expired, _candidateContext()],
          ),
          throwsArgumentError,
          reason: 'an active context makes the expired label false',
        );
      });

      test('expired boundary is inclusive at expiresAt', () {
        final CandidateContext context = _candidateContext();

        expect(
          () => _candidate(
            recoveredAt: context.expiresAt,
            outcome: CandidateOutcome.expired,
            candidateContexts: <CandidateContext>[context],
          ),
          returnsNormally,
        );
        expect(
          () => _candidate(
            recoveredAt: context.expiresAt.subtract(
              const Duration(microseconds: 1),
            ),
            outcome: CandidateOutcome.expired,
            candidateContexts: <CandidateContext>[context],
          ),
          throwsArgumentError,
        );
      });

      test('ambiguous needs distinct contexts and one active context', () {
        expect(
          () => _candidate(
            recoveredAt: _activeAt,
            outcome: CandidateOutcome.ambiguous,
            candidateContexts: <CandidateContext>[
              _candidateContext(requestId: 'request-1'),
              _alreadyExpiredContext(requestId: 'request-2'),
            ],
          ),
          returnsNormally,
          reason: 'mixed old and active contexts stay ambiguous',
        );
        expect(
          () => _candidate(
            recoveredAt: _expiredAt,
            outcome: CandidateOutcome.ambiguous,
            candidateContexts: <CandidateContext>[
              _alreadyExpiredContext(requestId: 'request-1'),
              _alreadyExpiredContext(requestId: 'request-2'),
            ],
          ),
          throwsArgumentError,
          reason: 'all-expired contexts are not ambiguous',
        );
      });

      test('classification after a later restart uses recoveredAt', () {
        final CandidateContext context = _candidateContext();
        expect(
          context.isExpiredAt(DateTime.now()),
          isTrue,
          reason: 'the context is expired against the wall clock today',
        );

        expect(
          () => _candidate(
            recoveredAt: _activeAt,
            outcome: CandidateOutcome.candidate,
            candidateContexts: <CandidateContext>[context],
          ),
          returnsNormally,
          reason: 'the historical record is classified at recoveredAt',
        );
      });
    });

    test('compares by value', () {
      final DateTime recoveredAt = DateTime.utc(2026, 1, 3);
      final RecoveredCandidate a = RecoveredCandidate(
        id: 'candidate-1',
        recoveredAt: recoveredAt,
        outcome: CandidateOutcome.orphaned,
      );
      final RecoveredCandidate b = RecoveredCandidate(
        id: 'candidate-1',
        recoveredAt: recoveredAt,
        outcome: CandidateOutcome.orphaned,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
        a,
        isNot(
          RecoveredCandidate(
            id: 'candidate-2',
            recoveredAt: recoveredAt,
            outcome: CandidateOutcome.orphaned,
          ),
        ),
      );
    });
  });
}
