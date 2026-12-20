import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/journal/journal_codec.dart';
import 'package:picker_recovery/src/journal/journal_exceptions.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';

Map<String, Object?> _contextJson({
  String key = 'draft-1/receipt',
  Map<String, Object?> metadata = const <String, Object?>{},
}) => <String, Object?>{'key': key, 'metadata': metadata};

Map<String, Object?> _requestJson({
  String id = 'request-1',
  String source = 'gallery',
  Map<String, Object?>? context,
  String requestedAt = '2026-01-01T10:00:00.000Z',
  String expiresAt = '2026-01-02T10:00:00.000Z',
  String status = 'pending',
  String? closedAt,
}) => <String, Object?>{
  'id': id,
  'source': source,
  'context': context ?? _contextJson(),
  'requestedAt': requestedAt,
  'expiresAt': expiresAt,
  'status': status,
  'closedAt': closedAt,
};

Map<String, Object?> _candidateContextJson({
  String requestId = 'request-1',
  Map<String, Object?>? context,
  String requestedAt = '2026-01-01T10:00:00.000Z',
  String expiresAt = '2026-01-02T10:00:00.000Z',
}) => <String, Object?>{
  'requestId': requestId,
  'context': context ?? _contextJson(),
  'requestedAt': requestedAt,
  'expiresAt': expiresAt,
};

Map<String, Object?> _candidateJson({
  String id = 'candidate-1',
  String recoveredAt = '2026-01-01T11:00:00.000Z',
  String outcome = 'candidate',
  List<Map<String, Object?>>? contexts,
  String copyState = 'pending',
  Map<String, Object?>? media,
  String resolution = 'unresolved',
  String? resolvedAt,
  String? acceptedRequestId,
}) => <String, Object?>{
  'id': id,
  'recoveredAt': recoveredAt,
  'outcome': outcome,
  'contexts': contexts ?? <Map<String, Object?>>[_candidateContextJson()],
  'copyState': copyState,
  'media': media,
  'resolution': resolution,
  'resolvedAt': resolvedAt,
  'acceptedRequestId': acceptedRequestId,
};

Map<String, Object?> _documentJson({
  int version = 1,
  int generation = 1,
  List<Map<String, Object?>>? requests,
  List<Map<String, Object?>>? candidates,
}) => <String, Object?>{
  'schemaVersion': version,
  'generation': generation,
  'requests': requests ?? <Map<String, Object?>>[_requestJson()],
  'candidates': candidates ?? <Map<String, Object?>>[_candidateJson()],
};

List<int> _bytes(Map<String, Object?> document) =>
    utf8.encode(jsonEncode(document));

JournalDocument _decodeDocument(Map<String, Object?> document) =>
    JournalCodec.decode(_bytes(document));

JournalState _roundTripState() {
  final DateTime requestedAt = DateTime.utc(2026, 1, 1, 10, 0, 0, 0, 123);
  final DateTime expiresAt = DateTime.utc(2026, 1, 2, 10, 0, 0, 0, 456);
  return JournalState(
    requests: <RequestRecord>[
      RequestRecord(
        id: 'request-1',
        source: PickSource.camera,
        context: PickContext(
          key: 'draft-1/receipt',
          metadata: <String, Object?>{
            'accountId': 'a1',
            'nested': <String, Object?>{
              'list': <Object?>[1, 2.5, true, null, 'text'],
            },
          },
        ),
        requestedAt: requestedAt,
        expiresAt: expiresAt,
      ),
      RequestRecord(
        id: 'request-2',
        source: PickSource.gallery,
        context: PickContext(key: 'draft-2/avatar'),
        requestedAt: requestedAt,
        expiresAt: expiresAt,
        status: RequestStatus.abandoned,
        closedAt: requestedAt.add(const Duration(minutes: 5)),
      ),
      RequestRecord(
        id: 'request-3',
        source: PickSource.gallery,
        context: PickContext(key: 'draft-3/photo'),
        requestedAt: requestedAt,
        expiresAt: expiresAt,
        status: RequestStatus.accepted,
        closedAt: requestedAt.add(const Duration(minutes: 6)),
      ),
    ],
    candidates: <CandidateRecord>[
      CandidateRecord(
        id: 'candidate-1',
        recoveredAt: requestedAt.add(const Duration(minutes: 1)),
        outcome: CandidateOutcome.candidate,
        contexts: <CandidateContext>[
          CandidateContext(
            requestId: 'request-1',
            context: PickContext(
              key: 'draft-1/receipt',
              metadata: <String, Object?>{
                'accountId': 'a1',
                'nested': <String, Object?>{
                  'list': <Object?>[1, 2.5, true, null, 'text'],
                },
              },
            ),
            requestedAt: requestedAt,
            expiresAt: expiresAt,
          ),
        ],
        media: StoredMedia(relativePath: 'candidates/one.jpg', length: 10),
        copyState: CopyState.complete,
      ),
      CandidateRecord(
        id: 'candidate-2',
        recoveredAt: requestedAt.add(const Duration(minutes: 2)),
        outcome: CandidateOutcome.orphaned,
        copyState: CopyState.pending,
        resolution: CandidateResolution.discarded,
        resolvedAt: requestedAt.add(const Duration(minutes: 3)),
      ),
    ],
  );
}

void main() {
  group('JournalCodec', () {
    test('round-trips records, nested metadata and sub-millisecond times', () {
      final JournalState state = _roundTripState();
      final List<int> encoded = JournalCodec.encode(
        JournalDocument(state: state, generation: 7),
      );
      final JournalDocument decoded = JournalCodec.decode(encoded);
      expect(decoded.generation, 7);
      expect(decoded.state, state);
      final RequestRecord request = decoded.state.requestById('request-1')!;
      expect(request.requestedAt.microsecond, 123);
      expect(request.expiresAt.microsecond, 456);
      expect(request.requestedAt.isUtc, isTrue);
      expect(request.context.metadata['accountId'], 'a1');
    });

    test('encodes deterministically', () {
      final JournalDocument document = JournalDocument(
        state: _roundTripState(),
        generation: 3,
      );
      expect(JournalCodec.encode(document), JournalCodec.encode(document));
    });

    test('decodes the documented version', () {
      expect(JournalCodec.schemaVersion, 1);
      final JournalDocument decoded = _decodeDocument(_documentJson());
      expect(decoded.generation, 1);
      expect(decoded.state.requests.single.id, 'request-1');
    });

    test('rejects bytes that are not a JSON object', () {
      expect(
        () => JournalCodec.decode(utf8.encode('[]')),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => JournalCodec.decode(utf8.encode('null')),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => JournalCodec.decode(<int>[]),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => JournalCodec.decode(<int>[0xff, 0xfe, 0xfd]),
        throwsA(isA<JournalFormatException>()),
      );
    });

    test('rejects a missing or unknown envelope field', () {
      final Map<String, Object?> missing = _documentJson()
        ..remove('generation');
      expect(
        () => _decodeDocument(missing),
        throwsA(isA<JournalFormatException>()),
      );
      final Map<String, Object?> unknown = _documentJson()
        ..['unexpected'] = true;
      expect(
        () => _decodeDocument(unknown),
        throwsA(isA<JournalFormatException>()),
      );
    });

    test('rejects an unsupported version instead of treating it as empty', () {
      for (final int version in <int>[0, 2, 99]) {
        expect(
          () => _decodeDocument(_documentJson(version: version)),
          throwsA(
            isA<UnsupportedJournalVersionException>()
                .having(
                  (UnsupportedJournalVersionException e) => e.foundVersion,
                  'foundVersion',
                  version,
                )
                .having(
                  (UnsupportedJournalVersionException e) => e.supportedVersion,
                  'supportedVersion',
                  1,
                ),
          ),
        );
      }
    });

    test('classifies a future version before checking v1 fields', () {
      final Map<String, Object?> extraKey = _documentJson(version: 99)
        ..['futureField'] = true;
      expect(
        () => _decodeDocument(extraKey),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      expect(
        () => _decodeDocument(<String, Object?>{
          'schemaVersion': 99,
          'generation': 1,
        }),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      // A malformed discriminator is still a strict format error.
      expect(
        () => _decodeDocument(<String, Object?>{'generation': 1}),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => _decodeDocument(<String, Object?>{
          'schemaVersion': '99',
          'generation': 1,
        }),
        throwsA(isA<JournalFormatException>()),
      );
    });

    test('rejects a non-integer or negative generation', () {
      for (final Object? generation in <Object?>['1', 1.5, -1, null]) {
        final Map<String, Object?> document = _documentJson();
        document['generation'] = generation;
        expect(
          () => _decodeDocument(document),
          throwsA(isA<JournalFormatException>()),
        );
      }
    });

    test('rejects unknown enum values instead of skipping records', () {
      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[_requestJson(source: 'files')],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[_requestJson(status: 'expired')],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => _decodeDocument(
          _documentJson(
            candidates: <Map<String, Object?>>[
              _candidateJson(outcome: 'matched'),
            ],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => _decodeDocument(
          _documentJson(
            candidates: <Map<String, Object?>>[
              _candidateJson(copyState: 'copying'),
            ],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => _decodeDocument(
          _documentJson(
            candidates: <Map<String, Object?>>[
              _candidateJson(resolution: 'resolved'),
            ],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
    });

    test('rejects malformed timestamps', () {
      for (final String value in <String>[
        'not-a-time',
        '2026-01-01T10:00:00',
        '2026-01-01',
      ]) {
        expect(
          () => _decodeDocument(
            _documentJson(
              requests: <Map<String, Object?>>[
                _requestJson(requestedAt: value),
              ],
            ),
          ),
          throwsA(isA<JournalFormatException>()),
        );
      }
      // A local time without an offset must not be silently accepted.
      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[
              _requestJson(requestedAt: '2026-01-01T10:00:00.000'),
            ],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
    });

    test('rejects duplicate ids from the record layer', () {
      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[_requestJson(), _requestJson()],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => _decodeDocument(
          _documentJson(
            candidates: <Map<String, Object?>>[
              _candidateJson(),
              _candidateJson(),
            ],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
    });

    test('rejects contradictory records from the record layer', () {
      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[
              _requestJson(
                requestedAt: '2026-01-01T09:00:00.000Z',
                expiresAt: '2026-01-02T09:00:00.000Z',
              ),
            ],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
      // Two pending requests.
      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[
              _requestJson(),
              _requestJson(id: 'request-2'),
            ],
            candidates: <Map<String, Object?>>[],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
    });

    test('rejects malformed metadata', () {
      final Map<String, Object?> deep = <String, Object?>{};
      Map<String, Object?> cursor = deep;
      for (int i = 0; i < 10; i++) {
        final Map<String, Object?> next = <String, Object?>{};
        cursor['n'] = next;
        cursor = next;
      }
      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[
              _requestJson(context: _contextJson(metadata: deep)),
            ],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
    });

    test('never echoes metadata values or media paths in errors', () {
      final Map<String, Object?> document = _documentJson(
        requests: <Map<String, Object?>>[
          _requestJson(
            context: _contextJson(
              metadata: <String, Object?>{'accountId': 'secret-account'},
            ),
            status: 'unknown-status',
          ),
        ],
      );
      try {
        _decodeDocument(document);
        fail('expected a format error');
      } on JournalFormatException catch (error) {
        expect(error.message, isNot(contains('secret-account')));
        expect(error.message, isNot(contains('draft-1')));
      }

      final Map<String, Object?> mediaDocument = _documentJson(
        candidates: <Map<String, Object?>>[
          _candidateJson(
            copyState: 'complete',
            media: <String, Object?>{
              'relativePath': '../outside.jpg',
              'length': 1,
            },
          ),
        ],
      );
      try {
        _decodeDocument(mediaDocument);
        fail('expected a format error');
      } on JournalFormatException catch (error) {
        expect(error.message, isNot(contains('outside.jpg')));
      }
    });

    test('rejects malformed field types', () {
      final Map<String, Object?> requestsNotList = _documentJson();
      requestsNotList['requests'] = 'nope';
      expect(
        () => _decodeDocument(requestsNotList),
        throwsA(isA<JournalFormatException>()),
      );

      final Map<String, Object?> contextsNotList = _documentJson(
        candidates: <Map<String, Object?>>[
          _candidateJson()..['contexts'] = 'nope',
        ],
      );
      expect(
        () => _decodeDocument(contextsNotList),
        throwsA(isA<JournalFormatException>()),
      );

      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[_requestJson()..['id'] = 1],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[_requestJson()..['source'] = 1],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[
              _requestJson()..['requestedAt'] = 1,
            ],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
      expect(
        () => _decodeDocument(
          _documentJson(
            requests: <Map<String, Object?>>[
              _requestJson(
                context: <String, Object?>{'key': 'draft', 'metadata': 'nope'},
              ),
            ],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
    });

    test('rejects a candidate context whose expiry precedes its request', () {
      expect(
        () => _decodeDocument(
          _documentJson(
            candidates: <Map<String, Object?>>[
              _candidateJson(
                contexts: <Map<String, Object?>>[
                  _candidateContextJson(
                    requestedAt: '2026-01-02T10:00:00.000Z',
                    expiresAt: '2026-01-01T10:00:00.000Z',
                  ),
                ],
              ),
            ],
          ),
        ),
        throwsA(isA<JournalFormatException>()),
      );
    });

    test('JournalDocument validates generations and compares by value', () {
      expect(
        () => JournalDocument(state: JournalState.empty(), generation: 0),
        throwsArgumentError,
      );
      final JournalDocument a = JournalDocument(
        state: JournalState.empty(),
        generation: 1,
      );
      final JournalDocument b = JournalDocument(
        state: JournalState.empty(),
        generation: 1,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
        a,
        isNot(JournalDocument(state: JournalState.empty(), generation: 2)),
      );
      expect(a.toString(), contains('generation: 1'));
    });

    test('accepts an empty journal', () {
      final JournalDocument decoded = _decodeDocument(
        _documentJson(
          requests: <Map<String, Object?>>[],
          candidates: <Map<String, Object?>>[],
        ),
      );
      expect(decoded.state, JournalState.empty());
    });
  });
}
