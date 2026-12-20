import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';

final DateTime _requestedAt = DateTime.utc(2026, 1, 1, 10);
final DateTime _expiresAt = DateTime.utc(2026, 1, 2, 10);

PickContext _context({
  String key = 'draft-1/receipt',
  Map<String, Object?> metadata = const <String, Object?>{},
}) => PickContext(key: key, metadata: metadata);

RequestRecord _request({
  String id = 'request-1',
  PickSource source = PickSource.gallery,
  PickContext? context,
  DateTime? requestedAt,
  DateTime? expiresAt,
  RequestStatus status = RequestStatus.pending,
  DateTime? closedAt,
}) => RequestRecord(
  id: id,
  source: source,
  context: context ?? _context(),
  requestedAt: requestedAt ?? _requestedAt,
  expiresAt: expiresAt ?? _expiresAt,
  status: status,
  closedAt: closedAt,
);

CandidateContext _candidateContext({
  String requestId = 'request-1',
  String key = 'draft-1/receipt',
  DateTime? requestedAt,
  DateTime? expiresAt,
  Map<String, Object?> metadata = const <String, Object?>{},
}) => CandidateContext(
  requestId: requestId,
  context: _context(key: key, metadata: metadata),
  requestedAt: requestedAt ?? _requestedAt,
  expiresAt: expiresAt ?? _expiresAt,
);

CandidateRecord _candidate({
  String id = 'candidate-1',
  DateTime? recoveredAt,
  CandidateOutcome outcome = CandidateOutcome.candidate,
  List<CandidateContext>? contexts,
  StoredMedia? media,
  CopyState? copyState,
  CandidateResolution resolution = CandidateResolution.unresolved,
  DateTime? resolvedAt,
  String? acceptedRequestId,
}) {
  final DateTime recovered = recoveredAt ?? DateTime.utc(2026, 1, 1, 11);
  return CandidateRecord(
    id: id,
    recoveredAt: recovered,
    outcome: outcome,
    contexts: contexts ?? <CandidateContext>[_candidateContext()],
    media: media,
    copyState: copyState,
    resolution: resolution,
    resolvedAt: resolvedAt,
    acceptedRequestId: acceptedRequestId,
  );
}

void main() {
  group('RequestRecord', () {
    test('normalizes timestamps to UTC', () {
      final RequestRecord record = _request(
        requestedAt: DateTime(2026, 1, 1, 10),
        expiresAt: DateTime(2026, 1, 2, 10),
      );
      expect(record.requestedAt.isUtc, isTrue);
      expect(record.expiresAt.isUtc, isTrue);
    });

    test('rejects an expiry that is not after the request time', () {
      expect(
        () => _request(requestedAt: _requestedAt, expiresAt: _requestedAt),
        throwsArgumentError,
      );
      expect(
        () => _request(
          requestedAt: _requestedAt,
          expiresAt: _requestedAt.subtract(const Duration(seconds: 1)),
        ),
        throwsArgumentError,
      );
    });

    test('rejects an invalid identifier', () {
      expect(() => _request(id: ''), throwsArgumentError);
      expect(
        () => _request(id: 'r' * (PickContext.maxKeyLength + 1)),
        throwsArgumentError,
      );
    });

    test('requires a close time exactly for a closed status', () {
      expect(
        () => _request(status: RequestStatus.abandoned),
        throwsArgumentError,
      );
      expect(
        () => _request(
          status: RequestStatus.pending,
          closedAt: DateTime.utc(2026, 1, 1, 12),
        ),
        throwsArgumentError,
      );
      expect(
        _request(
          status: RequestStatus.abandoned,
          closedAt: DateTime.utc(2026, 1, 1, 12),
        ).closedAt,
        DateTime.utc(2026, 1, 1, 12),
      );
    });

    test('rejects a close time before the request time', () {
      expect(
        () => _request(
          status: RequestStatus.discarded,
          closedAt: _requestedAt.subtract(const Duration(minutes: 1)),
        ),
        throwsArgumentError,
      );
    });

    test('reports whether the request is closed', () {
      expect(_request().isClosed, isFalse);
      expect(
        _request(
          status: RequestStatus.abandoned,
          closedAt: DateTime.utc(2026, 1, 1, 12),
        ).isClosed,
        isTrue,
      );
    });

    test('compares by value', () {
      expect(_request(), _request());
      expect(_request().hashCode, _request().hashCode);
      expect(_request(), isNot(_request(id: 'request-2')));
    });

    test('does not echo the context in toString', () {
      final RequestRecord record = _request(
        context: _context(metadata: <String, Object?>{'secret': 'value'}),
      );
      expect(record.toString(), isNot(contains('secret')));
      expect(record.toString(), isNot(contains('value')));
    });
  });

  group('CandidateRecord', () {
    test('round-trips every domain outcome through the record model', () {
      final DateTime recoveredAt = DateTime.utc(2026, 1, 1, 11);
      final List<CandidateRecord> records = <CandidateRecord>[
        _candidate(recoveredAt: recoveredAt),
        _candidate(
          id: 'candidate-ambiguous',
          recoveredAt: recoveredAt,
          outcome: CandidateOutcome.ambiguous,
          contexts: <CandidateContext>[
            _candidateContext(requestId: 'request-1'),
            _candidateContext(
              requestId: 'request-2',
              key: 'draft-2',
              requestedAt: DateTime.utc(2025, 12, 31),
              expiresAt: DateTime.utc(2026, 1, 1, 10, 30),
            ),
          ],
        ),
        _candidate(
          id: 'candidate-expired',
          recoveredAt: recoveredAt,
          outcome: CandidateOutcome.expired,
          contexts: <CandidateContext>[
            _candidateContext(
              requestedAt: DateTime.utc(2025, 12, 1),
              expiresAt: DateTime.utc(2025, 12, 2),
            ),
          ],
        ),
        _candidate(
          id: 'candidate-orphan',
          recoveredAt: recoveredAt,
          outcome: CandidateOutcome.orphaned,
          contexts: <CandidateContext>[],
        ),
        _candidate(
          id: 'candidate-unknown',
          recoveredAt: recoveredAt,
          outcome: CandidateOutcome.unknown,
          contexts: <CandidateContext>[],
        ),
        _candidate(
          id: 'candidate-media',
          recoveredAt: recoveredAt,
          media: StoredMedia(relativePath: 'candidates/one.jpg', length: 10),
          copyState: CopyState.complete,
        ),
      ];

      for (final CandidateRecord record in records) {
        final RecoveredCandidate rebuilt = record.toRecoveredCandidate();
        expect(rebuilt.id, record.id);
        expect(rebuilt.recoveredAt, record.recoveredAt);
        expect(rebuilt.outcome, record.outcome);
        expect(rebuilt.candidateContexts, record.contexts);
        expect(rebuilt.media, record.media);
        expect(rebuilt.copyState, record.copyState);
      }
    });

    test('rejects an invalid outcome, context or copy combination', () {
      final DateTime recoveredAt = DateTime.utc(2026, 1, 1, 11);
      // A candidate outcome with an expired context.
      expect(
        () => _candidate(
          recoveredAt: recoveredAt,
          contexts: <CandidateContext>[
            _candidateContext(
              requestedAt: DateTime.utc(2025, 12, 1),
              expiresAt: DateTime.utc(2025, 12, 2),
            ),
          ],
        ),
        throwsArgumentError,
      );
      // Media without a complete copy.
      expect(
        () => _candidate(
          recoveredAt: recoveredAt,
          media: StoredMedia(relativePath: 'candidates/one.jpg', length: 10),
        ),
        throwsArgumentError,
      );
      // An unknown outcome cannot have a copy state.
      expect(
        () => _candidate(
          recoveredAt: recoveredAt,
          outcome: CandidateOutcome.unknown,
          contexts: <CandidateContext>[],
          copyState: CopyState.pending,
        ),
        throwsArgumentError,
      );
      // Duplicate request ids.
      expect(
        () => _candidate(
          recoveredAt: recoveredAt,
          outcome: CandidateOutcome.ambiguous,
          contexts: <CandidateContext>[
            _candidateContext(),
            _candidateContext(),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('requires resolution fields to agree with the resolution', () {
      final DateTime recoveredAt = DateTime.utc(2026, 1, 1, 11);
      final DateTime resolvedAt = DateTime.utc(2026, 1, 1, 12);
      expect(
        () => _candidate(
          recoveredAt: recoveredAt,
          resolution: CandidateResolution.accepted,
        ),
        throwsArgumentError,
      );
      expect(
        () => _candidate(
          recoveredAt: recoveredAt,
          resolution: CandidateResolution.discarded,
          resolvedAt: resolvedAt,
          acceptedRequestId: 'request-1',
        ),
        throwsArgumentError,
      );
      expect(
        () => _candidate(
          recoveredAt: recoveredAt,
          resolution: CandidateResolution.unresolved,
          resolvedAt: resolvedAt,
        ),
        throwsArgumentError,
      );
      expect(
        () => _candidate(
          recoveredAt: recoveredAt,
          resolution: CandidateResolution.retained,
          resolvedAt: recoveredAt.subtract(const Duration(seconds: 1)),
        ),
        throwsArgumentError,
      );
      expect(
        _candidate(
          recoveredAt: recoveredAt,
          resolution: CandidateResolution.accepted,
          resolvedAt: resolvedAt,
          acceptedRequestId: 'request-1',
        ).acceptedRequestId,
        'request-1',
      );
    });

    test('reports whether the candidate is resolved', () {
      expect(_candidate().isResolved, isFalse);
      expect(
        _candidate(
          resolution: CandidateResolution.retained,
          resolvedAt: DateTime.utc(2026, 1, 1, 12),
        ).isResolved,
        isTrue,
      );
    });

    test('compares by value', () {
      expect(_candidate(), _candidate());
      expect(_candidate().hashCode, _candidate().hashCode);
      expect(_candidate(), isNot(_candidate(id: 'candidate-2')));
    });

    test('does not echo metadata in toString', () {
      final CandidateRecord record = _candidate(
        contexts: <CandidateContext>[
          _candidateContext(metadata: <String, Object?>{'secret': 'value'}),
        ],
      );
      expect(record.toString(), isNot(contains('secret')));
      expect(record.toString(), isNot(contains('value')));
    });
  });

  group('JournalState', () {
    test('is empty by default and keeps records in identifier order', () {
      expect(JournalState.empty().requests, isEmpty);
      expect(JournalState.empty().candidates, isEmpty);
      final RequestRecord closed = _request(
        status: RequestStatus.abandoned,
        closedAt: DateTime.utc(2026, 1, 1, 12),
      );
      final JournalState state = JournalState(
        requests: <RequestRecord>[
          RequestRecord(
            id: 'b',
            source: closed.source,
            context: closed.context,
            requestedAt: closed.requestedAt,
            expiresAt: closed.expiresAt,
            status: closed.status,
            closedAt: closed.closedAt,
          ),
          RequestRecord(
            id: 'a',
            source: closed.source,
            context: closed.context,
            requestedAt: closed.requestedAt,
            expiresAt: closed.expiresAt,
            status: closed.status,
            closedAt: closed.closedAt,
          ),
        ],
      );
      expect(
        state.requests.map((RequestRecord request) => request.id),
        <String>['a', 'b'],
      );
      expect(() => state.requests.add(_request()), throwsUnsupportedError);
    });

    test('rejects duplicate request and candidate ids', () {
      expect(
        () => JournalState(requests: <RequestRecord>[_request(), _request()]),
        throwsArgumentError,
      );
      expect(
        () => JournalState(
          candidates: <CandidateRecord>[_candidate(), _candidate()],
        ),
        throwsArgumentError,
      );
    });

    test('rejects two pending requests or two unresolved candidates', () {
      expect(
        () => JournalState(
          requests: <RequestRecord>[
            _request(id: 'a'),
            _request(id: 'b'),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => JournalState(
          candidates: <CandidateRecord>[
            _candidate(id: 'a'),
            _candidate(id: 'b'),
          ],
        ),
        throwsArgumentError,
      );
      // Closed requests and resolved candidates may accumulate.
      final JournalState state = JournalState(
        requests: <RequestRecord>[
          _request(
            id: 'a',
            status: RequestStatus.abandoned,
            closedAt: DateTime.utc(2026, 1, 1, 12),
          ),
          _request(
            id: 'b',
            status: RequestStatus.discarded,
            closedAt: DateTime.utc(2026, 1, 1, 12),
          ),
        ],
        candidates: <CandidateRecord>[
          _candidate(
            id: 'c1',
            contexts: <CandidateContext>[],
            outcome: CandidateOutcome.orphaned,
            resolution: CandidateResolution.retained,
            resolvedAt: DateTime.utc(2026, 1, 1, 12),
          ),
          _candidate(
            id: 'c2',
            contexts: <CandidateContext>[],
            outcome: CandidateOutcome.orphaned,
            resolution: CandidateResolution.retained,
            resolvedAt: DateTime.utc(2026, 1, 1, 12),
          ),
        ],
      );
      expect(state.requests, hasLength(2));
      expect(state.candidates, hasLength(2));
    });

    test('rejects a context that contradicts a journaled request', () {
      final RequestRecord request = _request();
      expect(
        () => JournalState(
          requests: <RequestRecord>[request],
          candidates: <CandidateRecord>[
            _candidate(
              contexts: <CandidateContext>[
                _candidateContext(
                  metadata: <String, Object?>{'accountId': 'other'},
                ),
              ],
            ),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => JournalState(
          requests: <RequestRecord>[request],
          candidates: <CandidateRecord>[
            _candidate(
              contexts: <CandidateContext>[
                _candidateContext(
                  requestedAt: request.requestedAt.add(
                    const Duration(minutes: 1),
                  ),
                ),
              ],
            ),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => JournalState(
          requests: <RequestRecord>[request],
          candidates: <CandidateRecord>[
            _candidate(
              contexts: <CandidateContext>[
                _candidateContext(
                  expiresAt: request.expiresAt.add(const Duration(minutes: 1)),
                ),
              ],
            ),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('keeps historical contexts after the request is gone', () {
      final CandidateRecord candidate = _candidate(
        contexts: <CandidateContext>[_candidateContext(requestId: 'cleaned')],
      );
      final JournalState state = JournalState(
        candidates: <CandidateRecord>[candidate],
      );
      expect(state.candidates.single.contexts.single.requestId, 'cleaned');
    });

    test('rejects an accepted candidate whose request is not accepted', () {
      expect(
        () => JournalState(
          requests: <RequestRecord>[_request()],
          candidates: <CandidateRecord>[
            _candidate(
              resolution: CandidateResolution.accepted,
              resolvedAt: DateTime.utc(2026, 1, 1, 12),
              acceptedRequestId: 'request-1',
            ),
          ],
        ),
        throwsArgumentError,
      );
      final JournalState state = JournalState(
        requests: <RequestRecord>[
          _request(
            status: RequestStatus.accepted,
            closedAt: DateTime.utc(2026, 1, 1, 12),
          ),
        ],
        candidates: <CandidateRecord>[
          _candidate(
            resolution: CandidateResolution.accepted,
            resolvedAt: DateTime.utc(2026, 1, 1, 12),
            acceptedRequestId: 'request-1',
          ),
        ],
      );
      expect(state.candidates.single.acceptedRequestId, 'request-1');
    });

    test('allows an accepted candidate whose request was already cleaned', () {
      final JournalState state = JournalState(
        candidates: <CandidateRecord>[
          _candidate(
            resolution: CandidateResolution.accepted,
            resolvedAt: DateTime.utc(2026, 1, 1, 12),
            acceptedRequestId: 'cleaned',
          ),
        ],
      );
      expect(state.candidates.single.resolution, CandidateResolution.accepted);
    });

    test('rejects two candidates that own the same media path', () {
      final StoredMedia media = StoredMedia(
        relativePath: 'candidates/one.jpg',
        length: 10,
      );
      expect(
        () => JournalState(
          candidates: <CandidateRecord>[
            _candidate(
              id: 'a',
              media: media,
              copyState: CopyState.complete,
              resolution: CandidateResolution.retained,
              resolvedAt: DateTime.utc(2026, 1, 1, 12),
            ),
            _candidate(
              id: 'b',
              media: media,
              copyState: CopyState.complete,
              resolution: CandidateResolution.retained,
              resolvedAt: DateTime.utc(2026, 1, 1, 12),
            ),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('derives candidateReady without storing a second operation', () {
      final JournalState state = JournalState(
        requests: <RequestRecord>[_request()],
        candidates: <CandidateRecord>[_candidate()],
      );
      expect(state.candidateReadyFor('request-1')?.id, 'candidate-1');
      expect(state.candidateReadyFor('request-2'), isNull);
      expect(state.pendingRequest?.id, 'request-1');
      expect(state.unresolvedCandidate?.id, 'candidate-1');
    });

    test('does not report candidateReady for a multi-context candidate', () {
      final JournalState state = JournalState(
        candidates: <CandidateRecord>[
          _candidate(
            outcome: CandidateOutcome.ambiguous,
            contexts: <CandidateContext>[
              _candidateContext(requestId: 'a'),
              _candidateContext(requestId: 'b'),
            ],
          ),
        ],
      );
      expect(state.candidateReadyFor('a'), isNull);
    });

    test('appends records through withRecords', () {
      final JournalState state = JournalState.empty().withRecords(
        requests: <RequestRecord>[_request()],
        candidates: <CandidateRecord>[_candidate()],
      );
      expect(state.requests, hasLength(1));
      expect(state.candidates, hasLength(1));
      expect(JournalState.empty().requests, isEmpty);
    });

    test('describes only counts in toString', () {
      final JournalState state = JournalState(
        requests: <RequestRecord>[_request()],
        candidates: <CandidateRecord>[_candidate()],
      );
      expect(state.toString(), 'JournalState(requests: 1, candidates: 1)');
      expect(state.toString(), isNot(contains('draft-1')));
    });

    test('compares by value', () {
      final JournalState a = JournalState(
        requests: <RequestRecord>[_request()],
      );
      final JournalState b = JournalState(
        requests: <RequestRecord>[_request()],
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(JournalState.empty()));
    });
  });
}
