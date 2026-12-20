import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/journal/file_journal_store.dart';
import 'package:picker_recovery/src/journal/journal_codec.dart';
import 'package:picker_recovery/src/journal/journal_exceptions.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';
import 'package:picker_recovery/src/journal/journal_store.dart';

final DateTime _requestedAt = DateTime.utc(2026, 1, 1, 10, 0, 0, 0, 123);
final DateTime _expiresAt = DateTime.utc(2026, 1, 2, 10, 0, 0, 0, 456);
final DateTime _recoveredAt = DateTime.utc(2026, 1, 1, 11);

late Directory _root;

String _path(String name) => '${_root.path}${Platform.pathSeparator}$name';

File _journalFile([String name = kJournalFileName]) => File(_path(name));

PickContext _context({
  String key = 'draft-1/receipt',
  Map<String, Object?> metadata = const <String, Object?>{},
}) => PickContext(key: key, metadata: metadata);

RequestRecord _request({
  String id = 'request-1',
  Map<String, Object?> metadata = const <String, Object?>{},
  RequestStatus status = RequestStatus.pending,
  DateTime? closedAt,
}) => RequestRecord(
  id: id,
  source: PickSource.gallery,
  context: _context(metadata: metadata),
  requestedAt: _requestedAt,
  expiresAt: _expiresAt,
  status: status,
  closedAt: closedAt,
);

CandidateContext _candidateContext({
  String requestId = 'request-1',
  Map<String, Object?> metadata = const <String, Object?>{},
}) => CandidateContext(
  requestId: requestId,
  context: _context(metadata: metadata),
  requestedAt: _requestedAt,
  expiresAt: _expiresAt,
);

CandidateRecord _candidate({
  String id = 'candidate-1',
  List<CandidateContext>? contexts,
  StoredMedia? media,
  CopyState? copyState,
  CandidateResolution resolution = CandidateResolution.unresolved,
  DateTime? resolvedAt,
  String? acceptedRequestId,
}) => CandidateRecord(
  id: id,
  recoveredAt: _recoveredAt,
  outcome: CandidateOutcome.candidate,
  contexts: contexts ?? <CandidateContext>[_candidateContext()],
  media: media,
  copyState: copyState,
  resolution: resolution,
  resolvedAt: resolvedAt,
  acceptedRequestId: acceptedRequestId,
);

JournalState _pendingState() => JournalState(
  requests: <RequestRecord>[_request()],
  candidates: <CandidateRecord>[_candidate()],
);

JournalState _acknowledgedState() {
  final DateTime resolvedAt = DateTime.utc(2026, 1, 1, 12);
  return JournalState(
    requests: <RequestRecord>[
      _request(status: RequestStatus.accepted, closedAt: resolvedAt),
    ],
    candidates: <CandidateRecord>[
      _candidate(
        media: StoredMedia(relativePath: 'candidates/one.jpg', length: 10),
        copyState: CopyState.complete,
        resolution: CandidateResolution.accepted,
        resolvedAt: resolvedAt,
        acceptedRequestId: 'request-1',
      ),
    ],
  );
}

Future<FileJournalStore> _open({JournalFaultInjector? faults}) async {
  final FileJournalStore store = FileJournalStore(_root, faultInjector: faults);
  await store.load();
  return store;
}

Future<void> _writeRaw(String name, List<int> bytes) =>
    _journalFile(name).writeAsBytes(bytes, flush: true);

List<int> _encode(JournalState state, int generation) =>
    JournalCodec.encode(JournalDocument(state: state, generation: generation));

List<int> _withVersion(List<int> bytes, int version) {
  final Map<String, Object?> json =
      jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
  json['schemaVersion'] = version;
  return utf8.encode(jsonEncode(json));
}

List<int> _futureWithExtraKeys(JournalState state, int generation) {
  final Map<String, Object?> json = jsonDecode(
    utf8.decode(_encode(state, generation)),
  ) as Map<String, Object?>;
  json['schemaVersion'] = 99;
  json['futureField'] = <String, Object?>{'added': true};
  return utf8.encode(jsonEncode(json));
}

List<int> _futureWithoutV1Fields(JournalState state, int generation) {
  final Map<String, Object?> json = jsonDecode(
    utf8.decode(_encode(state, generation)),
  ) as Map<String, Object?>;
  json['schemaVersion'] = 99;
  json.remove('requests');
  json.remove('candidates');
  return utf8.encode(jsonEncode(json));
}

List<String> _corruptFiles() => _root
    .listSync()
    .map((FileSystemEntity e) => e.path.split(Platform.pathSeparator).last)
    .where((String name) => name.startsWith(kJournalCorruptPrefix))
    .toList();

final class _InjectedFault implements Exception {
  _InjectedFault(this.phase);
  final JournalWritePhase phase;
  @override
  String toString() => 'injected fault at ${phase.name}';
}

void main() {
  setUp(() async {
    _root = await Directory.systemTemp.createTemp('picker_recovery_journal_');
  });

  tearDown(() async {
    if (await _root.exists()) {
      await _root.delete(recursive: true);
    }
  });

  group('fresh state', () {
    test(
      'a directory without journal files loads as fresh and empty',
      () async {
        final FileJournalStore store = await _open();
        final JournalSnapshot snapshot = await store.load();
        expect(snapshot.health, JournalHealth.fresh);
        expect(snapshot.generation, 0);
        expect(snapshot.state, JournalState.empty());
        expect(snapshot.canWrite, isTrue);
        expect(snapshot.degradedReason, isNull);
        expect(await _journalFile().exists(), isFalse);
        await store.close();
      },
    );

    test('a missing directory loads as fresh without being created', () async {
      final Directory missing = Directory(_path('missing'));
      final FileJournalStore store = FileJournalStore(missing);
      final JournalSnapshot snapshot = await store.load();
      expect(snapshot.health, JournalHealth.fresh);
      expect(await missing.exists(), isFalse);
      await store.close();
    });

    test('the first update writes generation 1 and no backup', () async {
      final FileJournalStore store = await _open();
      final JournalSnapshot snapshot = await store.update(
        (JournalState current) =>
            current.withRecords(requests: <RequestRecord>[_request()]),
      );
      expect(snapshot.health, JournalHealth.healthy);
      expect(snapshot.generation, 1);
      expect(await _journalFile().exists(), isTrue);
      expect(await _journalFile(kJournalBackupFileName).exists(), isFalse);
      final JournalDocument document = JournalCodec.decode(
        await _journalFile().readAsBytes(),
      );
      expect(document.generation, 1);
      expect(document.state.requests.single.id, 'request-1');
      await store.close();
    });
  });

  group('round trips', () {
    test('empty state survives a restart', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => current);
      await store.close();

      final FileJournalStore reopened = await _open();
      final JournalSnapshot snapshot = await reopened.load();
      expect(snapshot.state, JournalState.empty());
      expect(snapshot.generation, 1);
      await reopened.close();
    });

    test('pending and abandoned requests survive a restart', () async {
      final DateTime closedAt = DateTime.utc(2026, 1, 1, 12);
      final JournalState state = JournalState(
        requests: <RequestRecord>[
          _request(),
          _request(
            id: 'request-2',
            status: RequestStatus.abandoned,
            closedAt: closedAt,
          ),
        ],
      );
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => state);
      await store.close();

      final FileJournalStore reopened = await _open();
      final JournalSnapshot snapshot = await reopened.load();
      expect(snapshot.state, state);
      expect(
        snapshot.state.requestById('request-2')?.status,
        RequestStatus.abandoned,
      );
      expect(snapshot.state.requestById('request-2')?.closedAt, closedAt);
      await reopened.close();
    });

    test('a candidate and its acknowledgement survive a restart', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await store.update((JournalState current) => _acknowledgedState());
      await store.close();

      final FileJournalStore reopened = await _open();
      final JournalSnapshot snapshot = await reopened.load();
      expect(snapshot.generation, 2);
      final CandidateRecord candidate = snapshot.state.candidateById(
        'candidate-1',
      )!;
      expect(candidate.resolution, CandidateResolution.accepted);
      expect(candidate.acceptedRequestId, 'request-1');
      expect(candidate.media?.relativePath, 'candidates/one.jpg');
      expect(
        snapshot.state.requestById('request-1')?.status,
        RequestStatus.accepted,
      );
      // The backup still holds the previous generation.
      final JournalDocument backup = JournalCodec.decode(
        await _journalFile(kJournalBackupFileName).readAsBytes(),
      );
      expect(backup.generation, 1);
      expect(
        backup.state.candidateById('candidate-1')?.resolution,
        CandidateResolution.unresolved,
      );
      await reopened.close();
    });

    test('sub-millisecond expiry boundaries survive exactly', () async {
      final FileJournalStore store = await _open();
      await store.update(
        (JournalState current) =>
            JournalState(requests: <RequestRecord>[_request()]),
      );
      await store.close();

      final FileJournalStore reopened = await _open();
      final RequestRecord request = (await reopened.load()).state.requestById(
        'request-1',
      )!;
      expect(request.requestedAt.microsecond, 123);
      expect(request.expiresAt.microsecond, 456);
      expect(
        request.expiresAt.difference(request.requestedAt),
        const Duration(days: 1, microseconds: 333),
      );
      await reopened.close();
    });

    test('a historical candidate is not reclassified at load time', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await store.close();

      final FileJournalStore reopened = await _open();
      final CandidateRecord candidate =
          (await reopened.load()).state.unresolvedCandidate!;
      expect(candidate.recoveredAt, _recoveredAt);
      expect(candidate.outcome, CandidateOutcome.candidate);
      expect(
        candidate.contexts.single.isExpiredAt(DateTime.utc(2026, 12, 20)),
        isTrue,
      );
      expect(
        candidate.contexts.single.isExpiredAt(candidate.recoveredAt),
        isFalse,
      );
      await reopened.close();
    });

    test('nested metadata survives a restart unchanged', () async {
      final Map<String, Object?> metadata = <String, Object?>{
        'accountId': 'a1',
        'nested': <String, Object?>{
          'list': <Object?>[1, 2.5, true, null, 'text'],
          'map': <String, Object?>{'deep': <Object?>[]},
        },
      };
      final FileJournalStore store = await _open();
      await store.update(
        (JournalState current) => JournalState(
          requests: <RequestRecord>[_request(metadata: metadata)],
        ),
      );
      await store.close();

      final FileJournalStore reopened = await _open();
      final RequestRecord request = (await reopened.load()).state.requestById(
        'request-1',
      )!;
      expect(request.context.metadata, metadata);
      expect(
        () => (request.context.metadata['nested']! as Map<String, Object?>)
            .remove('list'),
        throwsUnsupportedError,
      );
      await reopened.close();
    });
  });

  group('trusted snapshot selection', () {
    test('a truncated primary falls back to the backup as degraded', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await store.update((JournalState current) => _acknowledgedState());
      await store.close();
      final List<int> primaryBytes = await _journalFile().readAsBytes();
      await _writeRaw(kJournalFileName, primaryBytes.sublist(0, 10));

      final FileJournalStore reopened = await _open();
      final JournalSnapshot snapshot = await reopened.load();
      expect(snapshot.health, JournalHealth.degraded);
      expect(snapshot.degradedReason, JournalDegradedReason.primaryInvalid);
      expect(snapshot.generation, 1);
      expect(snapshot.canWrite, isFalse);
      expect(
        snapshot.state.candidateById('candidate-1')?.resolution,
        CandidateResolution.unresolved,
      );
      await reopened.close();
    });

    test('a semantically invalid primary falls back to the backup', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.update((JournalState current) => _acknowledgedState());
      await setup.close();
      // Valid JSON at a supported version, but duplicate request ids.
      final Map<String, Object?> json = jsonDecode(
        utf8.decode(await _journalFile().readAsBytes()),
      ) as Map<String, Object?>;
      final List<Object?> requests = json['requests']! as List<Object?>;
      json['requests'] = <Object?>[requests.first, requests.first];
      await _writeRaw(kJournalFileName, utf8.encode(jsonEncode(json)));

      final FileJournalStore reopened = await _open();
      final JournalSnapshot snapshot = await reopened.load();
      expect(snapshot.health, JournalHealth.degraded);
      expect(snapshot.degradedReason, JournalDegradedReason.primaryInvalid);
      expect(snapshot.generation, 1);
      await reopened.close();
    });

    test('a damaged backup does not affect a valid primary', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await store.update((JournalState current) => _acknowledgedState());
      await store.close();
      await _writeRaw(kJournalBackupFileName, utf8.encode('{not json'));

      final FileJournalStore reopened = await _open();
      final JournalSnapshot snapshot = await reopened.load();
      expect(snapshot.health, JournalHealth.healthy);
      expect(snapshot.generation, 2);
      expect(
        snapshot.state.candidateById('candidate-1')?.resolution,
        CandidateResolution.accepted,
      );
      await reopened.close();
    });

    test('a missing primary uses the backup as degraded', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await store.update((JournalState current) => _acknowledgedState());
      await store.close();
      await _journalFile().delete();

      final FileJournalStore reopened = await _open();
      final JournalSnapshot snapshot = await reopened.load();
      expect(snapshot.health, JournalHealth.degraded);
      expect(snapshot.degradedReason, JournalDegradedReason.primaryMissing);
      expect(snapshot.generation, 1);
      expect(snapshot.canWrite, isFalse);
      await reopened.close();
    });

    test('an unreadable primary is reported as degraded', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await store.update((JournalState current) => _acknowledgedState());
      await store.close();
      // A directory where the primary file is expected makes reads fail.
      await _journalFile().delete();
      await Directory(_path(kJournalFileName)).create();

      final FileJournalStore reopened = await _open();
      final JournalSnapshot snapshot = await reopened.load();
      expect(snapshot.health, JournalHealth.degraded);
      expect(snapshot.degradedReason, JournalDegradedReason.primaryUnreadable);
      expect(snapshot.generation, 1);
      await reopened.close();
    });

    test('a corrupt primary without a backup is not read as empty', () async {
      await _writeRaw(kJournalFileName, utf8.encode('{broken'));
      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(isA<JournalCorruptedException>()),
      );
      expect(await _journalFile().readAsBytes(), utf8.encode('{broken'));
      await store.close();
    });

    test('a backup newer than the primary is a contradiction', () async {
      await _writeRaw(kJournalFileName, _encode(JournalState.empty(), 1));
      await _writeRaw(kJournalBackupFileName, _encode(_pendingState(), 2));
      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(isA<JournalCorruptedException>()),
      );
      await store.close();
    });

    test('a stale temporary file is ignored and later replaced', () async {
      await _writeRaw(kJournalTempFileName, utf8.encode('partial'));
      await _writeRaw(kJournalBackupTempFileName, utf8.encode('partial'));
      final FileJournalStore store = await _open();
      expect((await store.load()).health, JournalHealth.fresh);
      final JournalSnapshot snapshot = await store.update(
        (JournalState current) => _pendingState(),
      );
      expect(snapshot.generation, 1);
      expect(
        JournalCodec.decode(await _journalFile().readAsBytes()).generation,
        1,
      );
      await store.close();
    });
  });

  group('unsupported versions', () {
    test('a future primary version is refused and left untouched', () async {
      final List<int> future = _encode(JournalState.empty(), 5);
      final Map<String, Object?> json =
          jsonDecode(utf8.decode(future)) as Map<String, Object?>;
      json['schemaVersion'] = 99;
      final List<int> bytes = utf8.encode(jsonEncode(json));
      await _writeRaw(kJournalFileName, bytes);

      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(
          isA<UnsupportedJournalVersionException>().having(
            (UnsupportedJournalVersionException e) => e.foundVersion,
            'foundVersion',
            99,
          ),
        ),
      );
      expect(await _journalFile().readAsBytes(), bytes);
      await store.close();
    });

    test('a future backup version is not overwritten by a commit', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await store.close();
      final Map<String, Object?> json = jsonDecode(
        utf8.decode(await _journalFile().readAsBytes()),
      ) as Map<String, Object?>;
      json['schemaVersion'] = 99;
      final List<int> futureBackup = utf8.encode(jsonEncode(json));
      await _writeRaw(kJournalBackupFileName, futureBackup);

      final FileJournalStore reopened = FileJournalStore(_root);
      await expectLater(
        reopened.load(),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      expect(
        await _journalFile(kJournalBackupFileName).readAsBytes(),
        futureBackup,
      );
      await reopened.close();
    });

    test('recovery never overwrites a future primary', () async {
      final List<int> future = _encode(JournalState.empty(), 5);
      final Map<String, Object?> json =
          jsonDecode(utf8.decode(future)) as Map<String, Object?>;
      json['schemaVersion'] = 99;
      final List<int> bytes = utf8.encode(jsonEncode(json));
      await _writeRaw(kJournalFileName, bytes);
      await _writeRaw(kJournalBackupFileName, _encode(_pendingState(), 1));

      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      await expectLater(
        store.recoverFromBackup(),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      expect(await _journalFile().readAsBytes(), bytes);
      await store.close();
    });
  });

  group('degraded handling', () {
    test(
      'a stale backup cannot silently resurrect an acknowledged item',
      () async {
        final FileJournalStore store = await _open();
        await store.update((JournalState current) => _pendingState());
        await store.update((JournalState current) => _acknowledgedState());
        await store.close();
        final List<int> primary = await _journalFile().readAsBytes();
        await _writeRaw(kJournalFileName, primary.sublist(0, 5));

        final FileJournalStore reopened = await _open();
        final JournalSnapshot snapshot = await reopened.load();
        expect(snapshot.health, JournalHealth.degraded);
        expect(
          snapshot.state.candidateById('candidate-1')?.resolution,
          CandidateResolution.unresolved,
        );
        // A write would silently replay the stale generation, so it is refused.
        await expectLater(
          reopened.update(
            (JournalState current) => current.withRecords(
              requests: <RequestRecord>[
                _request(
                  id: 'request-9',
                  status: RequestStatus.abandoned,
                  closedAt: DateTime.utc(2026, 1, 1, 13),
                ),
              ],
            ),
          ),
          throwsA(isA<JournalRecoveryRequiredException>()),
        );
        expect(await _journalFile().readAsBytes(), primary.sublist(0, 5));
        await reopened.close();
      },
    );

    test('invalid data is never silently rewritten', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await store.close();
      final List<int> invalid = utf8.encode('{"schemaVersion":1}');
      await _writeRaw(kJournalFileName, invalid);

      final FileJournalStore reopened = FileJournalStore(_root);
      await expectLater(
        reopened.load(),
        throwsA(isA<JournalCorruptedException>()),
      );
      expect(await _journalFile().readAsBytes(), invalid);
      await expectLater(
        reopened.update((JournalState current) => current),
        throwsA(isA<JournalCorruptedException>()),
      );
      expect(await _journalFile().readAsBytes(), invalid);
      await reopened.close();
    });

    test(
      'explicit recovery preserves the damaged primary and continues',
      () async {
        final FileJournalStore store = await _open();
        await store.update((JournalState current) => _pendingState());
        await store.update((JournalState current) => _acknowledgedState());
        await store.close();
        final List<int> damaged = (await _journalFile().readAsBytes()).sublist(
          0,
          7,
        );
        await _writeRaw(kJournalFileName, damaged);
        final File notes = _journalFile('notes.txt');
        await notes.writeAsString('keep me');

        final FileJournalStore reopened = await _open();
        expect((await reopened.load()).health, JournalHealth.degraded);
        final JournalSnapshot recovered = await reopened.recoverFromBackup();
        expect(recovered.health, JournalHealth.healthy);
        expect(recovered.generation, 2);
        expect(
          recovered.state.candidateById('candidate-1')?.resolution,
          CandidateResolution.unresolved,
        );
        expect(await notes.readAsString(), 'keep me');
        expect(
          await _journalFile('journal.corrupt.1.json').readAsBytes(),
          damaged,
        );
        expect(
          JournalCodec.decode(await _journalFile().readAsBytes()).generation,
          2,
        );
        await reopened.close();
      },
    );

    test('explicit recovery from a missing primary keeps the backup', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await store.update((JournalState current) => _acknowledgedState());
      await store.close();
      await _journalFile().delete();

      final FileJournalStore reopened = await _open();
      expect(
        (await reopened.load()).degradedReason,
        JournalDegradedReason.primaryMissing,
      );
      final JournalSnapshot recovered = await reopened.recoverFromBackup();
      expect(recovered.health, JournalHealth.healthy);
      expect(recovered.generation, 2);
      expect(
        JournalCodec.decode(
          await _journalFile(kJournalBackupFileName).readAsBytes(),
        ).generation,
        1,
      );
      await reopened.close();
    });

    test('recovery is a no-op on a healthy journal', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      final JournalSnapshot snapshot = await store.recoverFromBackup();
      expect(snapshot.health, JournalHealth.healthy);
      expect(snapshot.generation, 1);
      await store.close();
    });

    test('recovery on a fresh journal writes nothing', () async {
      final FileJournalStore store = await _open();
      final JournalSnapshot snapshot = await store.recoverFromBackup();
      expect(snapshot.health, JournalHealth.fresh);
      expect(await _journalFile().exists(), isFalse);
      await store.close();
    });
  });

  group('interrupted writes', () {
    final Map<JournalWritePhase, int> expectedGeneration =
        <JournalWritePhase, int>{
          JournalWritePhase.beforeTempWrite: 2,
          JournalWritePhase.afterTempWrite: 2,
          JournalWritePhase.beforeBackupCopy: 2,
          JournalWritePhase.afterBackupWrite: 2,
          JournalWritePhase.afterBackupReplace: 2,
          JournalWritePhase.beforePrimaryReplace: 2,
          JournalWritePhase.afterPrimaryReplace: 3,
        };

    for (final JournalWritePhase phase in JournalWritePhase.values) {
      test('a fault at ${phase.name} leaves a complete generation', () async {
        final FileJournalStore setup = await _open();
        await setup.update((JournalState current) => _pendingState());
        await setup.update(
          (JournalState current) => current.withRecords(
            requests: <RequestRecord>[
              _request(
                id: 'request-2',
                status: RequestStatus.abandoned,
                closedAt: DateTime.utc(2026, 1, 1, 12),
              ),
            ],
          ),
        );
        await setup.close();

        final FileJournalStore failing = FileJournalStore(
          _root,
          faultInjector: (JournalWritePhase current) {
            if (current == phase) {
              throw _InjectedFault(current);
            }
          },
        );
        await failing.load();
        await expectLater(
          failing.update(
            (JournalState current) => current.withRecords(
              requests: <RequestRecord>[
                _request(
                  id: 'request-3',
                  status: RequestStatus.discarded,
                  closedAt: DateTime.utc(2026, 1, 1, 13),
                ),
              ],
            ),
          ),
          throwsA(isA<_InjectedFault>()),
        );
        await failing.close();

        final FileJournalStore reopened = await _open();
        final JournalSnapshot snapshot = await reopened.load();
        expect(snapshot.health, JournalHealth.healthy);
        expect(snapshot.generation, expectedGeneration[phase]);
        expect(snapshot.state.requestById('request-1'), isNotNull);
        expect(snapshot.state.requestById('request-2'), isNotNull);
        expect(
          snapshot.state.requestById('request-3') != null,
          phase == JournalWritePhase.afterPrimaryReplace,
        );
        await reopened.close();
      });
    }

    test('a failed write does not deadlock later writes', () async {
      bool failed = false;
      final FileJournalStore store = FileJournalStore(
        _root,
        faultInjector: (JournalWritePhase phase) {
          if (!failed && phase == JournalWritePhase.afterTempWrite) {
            failed = true;
            throw _InjectedFault(phase);
          }
        },
      );
      await store.load();
      await expectLater(
        store.update((JournalState current) => _pendingState()),
        throwsA(isA<_InjectedFault>()),
      );
      final JournalSnapshot snapshot = await store.update(
        (JournalState current) => current,
      );
      expect(snapshot.generation, 1);
      expect(snapshot.state, JournalState.empty());
      await store.close();
    });
  });

  group('ownership and serialization', () {
    test('overlapping updates are serialized without losing one', () async {
      final FileJournalStore store = await _open();
      final List<JournalSnapshot> snapshots = await Future.wait(
        <Future<JournalSnapshot>>[
          store.update(
            (JournalState current) =>
                current.withRecords(requests: <RequestRecord>[_request()]),
          ),
          store.update(
            (JournalState current) => current.withRecords(
              candidates: <CandidateRecord>[_candidate()],
            ),
          ),
        ],
      );
      expect(snapshots.map((JournalSnapshot s) => s.generation), <int>[1, 2]);
      final JournalSnapshot finalSnapshot = await store.load();
      expect(finalSnapshot.generation, 2);
      expect(finalSnapshot.state.requestById('request-1'), isNotNull);
      expect(finalSnapshot.state.candidateById('candidate-1'), isNotNull);
      await store.close();
    });

    test('a failing change does not consume a generation', () async {
      final FileJournalStore store = await _open();
      await expectLater(
        store.update((JournalState current) => throw StateError('nope')),
        throwsStateError,
      );
      final JournalSnapshot snapshot = await store.update(
        (JournalState current) => current,
      );
      expect(snapshot.generation, 1);
      await store.close();
    });

    test('unrelated files in the private root are preserved', () async {
      final File notes = _journalFile('notes.txt');
      await notes.writeAsString('keep');
      final File otherJson = _journalFile('other.json');
      await otherJson.writeAsString('{"keep":true}');
      final Directory nested = Directory(_path('nested'));
      await nested.create();
      final File nestedFile = File(
        '${nested.path}${Platform.pathSeparator}data.bin',
      );
      await nestedFile.writeAsBytes(<int>[1, 2, 3]);

      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await store.update((JournalState current) => _acknowledgedState());
      await store.close();
      await _writeRaw(kJournalFileName, utf8.encode('{broken'));
      final FileJournalStore reopened = await _open();
      await reopened.recoverFromBackup();
      await reopened.close();

      expect(await notes.readAsString(), 'keep');
      expect(await otherJson.readAsString(), '{"keep":true}');
      expect(await nestedFile.readAsBytes(), <int>[1, 2, 3]);
      expect(
        _root.listSync().map(
          (FileSystemEntity e) => e.path.split(Platform.pathSeparator).last,
        ),
        containsAll(<String>['notes.txt', 'other.json', 'nested']),
      );
    });
  });

  group('damaged combinations', () {
    test('a damaged primary and damaged backup are corruption', () async {
      await _writeRaw(kJournalFileName, utf8.encode('{broken'));
      await _writeRaw(kJournalBackupFileName, utf8.encode('{broken'));
      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(isA<JournalCorruptedException>()),
      );
      expect(await _journalFile().readAsBytes(), utf8.encode('{broken'));
      expect(
        await _journalFile(kJournalBackupFileName).readAsBytes(),
        utf8.encode('{broken'),
      );
      await store.close();
    });

    test('a damaged primary and future backup are unsupported', () async {
      await _writeRaw(kJournalFileName, utf8.encode('{broken'));
      final List<int> future = _withVersion(_encode(_pendingState(), 1), 99);
      await _writeRaw(kJournalBackupFileName, future);
      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      expect(await _journalFile(kJournalBackupFileName).readAsBytes(), future);
      await store.close();
    });

    test('a damaged primary and unreadable backup are corruption', () async {
      await _writeRaw(kJournalFileName, utf8.encode('{broken'));
      await Directory(_path(kJournalBackupFileName)).create();
      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(isA<JournalCorruptedException>()),
      );
      await store.close();
    });

    test('an unreadable backup does not affect a valid primary', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.close();
      await Directory(_path(kJournalBackupFileName)).create();

      final FileJournalStore store = await _open();
      expect((await store.load()).health, JournalHealth.healthy);
      await store.close();
    });
  });

  group('recovery failures', () {
    test('a backup that changed after loading is rejected', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.update((JournalState current) => _acknowledgedState());
      await setup.close();
      await _writeRaw(kJournalFileName, utf8.encode('{broken'));

      final FileJournalStore store = await _open();
      expect((await store.load()).health, JournalHealth.degraded);
      await _writeRaw(kJournalBackupFileName, _encode(JournalState.empty(), 1));
      await expectLater(
        store.recoverFromBackup(),
        throwsA(isA<JournalCorruptedException>()),
      );
      await store.close();
    });

    test('a backup damaged after loading is rejected', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.update((JournalState current) => _acknowledgedState());
      await setup.close();
      await _writeRaw(kJournalFileName, utf8.encode('{broken'));

      final FileJournalStore store = await _open();
      await store.load();
      await _writeRaw(kJournalBackupFileName, utf8.encode('{broken'));
      await expectLater(
        store.recoverFromBackup(),
        throwsA(isA<JournalCorruptedException>()),
      );
      await store.close();
    });

    test('an unreadable backup during recovery fails safely', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.update((JournalState current) => _acknowledgedState());
      await setup.close();
      await _writeRaw(kJournalFileName, utf8.encode('{broken'));

      final FileJournalStore store = await _open();
      await store.load();
      await _journalFile(kJournalBackupFileName).delete();
      await Directory(_path(kJournalBackupFileName)).create();
      await expectLater(
        store.recoverFromBackup(),
        throwsA(isA<JournalPersistenceException>()),
      );
      await store.close();
    });

    test(
      'an unreadable damaged primary during recovery fails safely',
      () async {
        final FileJournalStore setup = await _open();
        await setup.update((JournalState current) => _pendingState());
        await setup.update((JournalState current) => _acknowledgedState());
        await setup.close();
        await _writeRaw(kJournalFileName, utf8.encode('{broken'));

        final FileJournalStore store = await _open();
        await store.load();
        await _journalFile().delete();
        await Directory(_path(kJournalFileName)).create();
        await expectLater(
          store.recoverFromBackup(),
          throwsA(isA<JournalPersistenceException>()),
        );
        await store.close();
      },
    );

    test(
      'a backup upgraded to a future version is never overwritten',
      () async {
        final FileJournalStore setup = await _open();
        await setup.update((JournalState current) => _pendingState());
        await setup.update((JournalState current) => _acknowledgedState());
        await setup.close();
        await _writeRaw(kJournalFileName, utf8.encode('{broken'));

        final FileJournalStore store = await _open();
        await store.load();
        final List<int> future = _withVersion(_encode(_pendingState(), 1), 99);
        await _writeRaw(kJournalBackupFileName, future);
        await expectLater(
          store.recoverFromBackup(),
          throwsA(isA<UnsupportedJournalVersionException>()),
        );
        expect(
          await _journalFile(kJournalBackupFileName).readAsBytes(),
          future,
        );
        await store.close();
      },
    );

    test('a primary that became valid blocks recovery', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.update((JournalState current) => _acknowledgedState());
      await setup.close();
      await _writeRaw(kJournalFileName, utf8.encode('{broken'));

      final FileJournalStore store = await _open();
      await store.load();
      await _writeRaw(kJournalFileName, _encode(_acknowledgedState(), 2));
      await expectLater(
        store.recoverFromBackup(),
        throwsA(isA<JournalCorruptedException>()),
      );
      await store.close();
    });

    test('a second incident quarantines under the next free name', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.update((JournalState current) => _acknowledgedState());
      await setup.close();

      await _writeRaw(kJournalFileName, utf8.encode('{broken-1'));
      final FileJournalStore first = await _open();
      await first.load();
      await first.recoverFromBackup();
      await first.close();

      await _writeRaw(kJournalFileName, utf8.encode('{broken-2'));
      final FileJournalStore second = await _open();
      await second.load();
      await second.recoverFromBackup();
      await second.close();

      expect(
        await _journalFile('journal.corrupt.1.json').readAsString(),
        '{broken-1',
      );
      expect(
        await _journalFile('journal.corrupt.2.json').readAsString(),
        '{broken-2',
      );
    });
  });

  group('commit failures', () {
    test('an unusable root fails the commit', () async {
      final Directory nested = Directory(_path('nested'));
      final FileJournalStore store = FileJournalStore(nested);
      await store.load();
      await File(nested.path).writeAsString('x');
      await expectLater(
        store.update((JournalState current) => _pendingState()),
        throwsA(isA<JournalPersistenceException>()),
      );
      await store.close();
    });

    test('a blocked temporary file fails the commit', () async {
      final FileJournalStore store = await _open();
      await Directory(_path(kJournalTempFileName)).create();
      await expectLater(
        store.update((JournalState current) => _pendingState()),
        throwsA(isA<JournalPersistenceException>()),
      );
      expect(await _journalFile().exists(), isFalse);
      await store.close();
    });

    test('an unreadable primary fails the backup copy', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await _journalFile().delete();
      await Directory(_path(kJournalFileName)).create();
      await expectLater(
        store.update((JournalState current) => current),
        throwsA(isA<JournalPersistenceException>()),
      );
      await store.close();
    });

    test('a blocked backup temporary file fails the commit', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      await Directory(_path(kJournalBackupTempFileName)).create();
      await expectLater(
        store.update((JournalState current) => current),
        throwsA(isA<JournalPersistenceException>()),
      );
      await store.close();
    });

    test('a blocked backup path fails the backup replace', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.close();

      final FileJournalStore store = FileJournalStore(
        _root,
        faultInjector: (JournalWritePhase phase) {
          if (phase == JournalWritePhase.afterBackupWrite) {
            Directory(_path(kJournalBackupFileName)).createSync();
          }
        },
      );
      await store.load();
      await expectLater(
        store.update((JournalState current) => current),
        throwsA(isA<JournalPersistenceException>()),
      );
      await store.close();
    });

    test('a blocked primary path fails the primary replace', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.close();

      final FileJournalStore store = FileJournalStore(
        _root,
        faultInjector: (JournalWritePhase phase) {
          if (phase == JournalWritePhase.afterBackupReplace) {
            File(_path(kJournalFileName)).deleteSync();
            Directory(_path(kJournalFileName)).createSync();
          }
        },
      );
      await store.load();
      await expectLater(
        store.update((JournalState current) => current),
        throwsA(isA<JournalPersistenceException>()),
      );
      await store.close();
    });
  });

  group('future formats are preserved', () {
    test('a future primary with extra keys is never repaired', () async {
      final List<int> future = _futureWithExtraKeys(_pendingState(), 5);
      final List<int> backupBytes = _encode(_pendingState(), 1);
      await _writeRaw(kJournalFileName, future);
      await _writeRaw(kJournalBackupFileName, backupBytes);

      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      await expectLater(
        store.update(
          (JournalState current) => current.withRecords(
            requests: <RequestRecord>[
              _request(
                id: 'request-9',
                status: RequestStatus.abandoned,
                closedAt: DateTime.utc(2026, 1, 1, 13),
              ),
            ],
          ),
        ),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      expect(await _journalFile().readAsBytes(), future);
      expect(
        await _journalFile(kJournalBackupFileName).readAsBytes(),
        backupBytes,
      );
      expect(_corruptFiles(), isEmpty);
      await store.close();
    });

    test('a future primary without v1 fields is never quarantined', () async {
      final List<int> future = _futureWithoutV1Fields(_pendingState(), 5);
      final List<int> backupBytes = _encode(_pendingState(), 1);
      await _writeRaw(kJournalFileName, future);
      await _writeRaw(kJournalBackupFileName, backupBytes);

      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      await expectLater(
        store.recoverFromBackup(),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      expect(await _journalFile().readAsBytes(), future);
      expect(
        await _journalFile(kJournalBackupFileName).readAsBytes(),
        backupBytes,
      );
      expect(_corruptFiles(), isEmpty);
      await store.close();
    });

    test('a future backup with extra keys blocks a healthy primary', () async {
      final List<int> primaryBytes = _encode(_pendingState(), 2);
      final List<int> future = _futureWithExtraKeys(_pendingState(), 1);
      await _writeRaw(kJournalFileName, primaryBytes);
      await _writeRaw(kJournalBackupFileName, future);

      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      await expectLater(
        store.update((JournalState current) => current),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      expect(await _journalFile().readAsBytes(), primaryBytes);
      expect(await _journalFile(kJournalBackupFileName).readAsBytes(), future);
      await store.close();
    });

    test(
      'a future backup without v1 fields blocks a healthy primary',
      () async {
        final List<int> primaryBytes = _encode(_pendingState(), 2);
        final List<int> future = _futureWithoutV1Fields(_pendingState(), 1);
        await _writeRaw(kJournalFileName, primaryBytes);
        await _writeRaw(kJournalBackupFileName, future);

        final FileJournalStore store = FileJournalStore(_root);
        await expectLater(
          store.load(),
          throwsA(isA<UnsupportedJournalVersionException>()),
        );
        await expectLater(
          store.update((JournalState current) => current),
          throwsA(isA<UnsupportedJournalVersionException>()),
        );
        expect(await _journalFile().readAsBytes(), primaryBytes);
        expect(
          await _journalFile(kJournalBackupFileName).readAsBytes(),
          future,
        );
        await store.close();
      },
    );

    test('a future backup is not reclassified as corruption', () async {
      final List<int> damaged = utf8.encode('{broken');
      final List<int> future = _futureWithExtraKeys(_pendingState(), 1);
      await _writeRaw(kJournalFileName, damaged);
      await _writeRaw(kJournalBackupFileName, future);

      final FileJournalStore store = FileJournalStore(_root);
      await expectLater(
        store.load(),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      expect(await _journalFile().readAsBytes(), damaged);
      expect(await _journalFile(kJournalBackupFileName).readAsBytes(), future);
      await store.close();
    });
  });

  group('stale snapshots cannot authorize writes', () {
    test(
      'a failed load over a fresh snapshot does not authorize gen 1',
      () async {
        final FileJournalStore store = await _open();
        expect((await store.load()).generation, 0);
        final List<int> future = _futureWithExtraKeys(JournalState.empty(), 1);
        await _writeRaw(kJournalFileName, future);

        await expectLater(
          store.load(),
          throwsA(isA<UnsupportedJournalVersionException>()),
        );
        await expectLater(
          store.update((JournalState current) => _pendingState()),
          throwsA(isA<UnsupportedJournalVersionException>()),
        );
        expect(await _journalFile().readAsBytes(), future);
        expect(await _journalFile(kJournalBackupFileName).exists(), isFalse);
        await store.close();
      },
    );

    test(
      'a failed load over a healthy snapshot does not authorize a write',
      () async {
        final FileJournalStore setup = await _open();
        await setup.update((JournalState current) => _pendingState());
        await setup.close();

        final FileJournalStore store = FileJournalStore(_root);
        await store.load();
        final List<int> future = _futureWithExtraKeys(_pendingState(), 2);
        await _writeRaw(kJournalFileName, future);
        await expectLater(
          store.load(),
          throwsA(isA<UnsupportedJournalVersionException>()),
        );
        await expectLater(
          store.update((JournalState current) => current),
          throwsA(isA<UnsupportedJournalVersionException>()),
        );
        expect(await _journalFile().readAsBytes(), future);
        expect(await _journalFile(kJournalBackupFileName).exists(), isFalse);
        await store.close();
      },
    );

    test('an update without a reload revalidates a future primary', () async {
      final FileJournalStore store = await _open();
      await store.update((JournalState current) => _pendingState());
      final List<int> future = _futureWithExtraKeys(_pendingState(), 2);
      await _writeRaw(kJournalFileName, future);

      await expectLater(
        store.update((JournalState current) => current),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      expect(await _journalFile().readAsBytes(), future);
      expect(await _journalFile(kJournalBackupFileName).exists(), isFalse);
      await store.close();
    });

    test('an update without a reload revalidates a future backup', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.update((JournalState current) => _acknowledgedState());
      await setup.close();

      final FileJournalStore store = FileJournalStore(_root);
      await store.load();
      final List<int> primaryBytes = await _journalFile().readAsBytes();
      final List<int> future = _futureWithExtraKeys(_pendingState(), 1);
      await _writeRaw(kJournalBackupFileName, future);

      await expectLater(
        store.update((JournalState current) => current),
        throwsA(isA<UnsupportedJournalVersionException>()),
      );
      expect(await _journalFile().readAsBytes(), primaryBytes);
      expect(await _journalFile(kJournalBackupFileName).readAsBytes(), future);
      await store.close();
    });

    test(
      'an update cannot rotate a damaged primary over the last backup',
      () async {
        final FileJournalStore setup = await _open();
        await setup.update((JournalState current) => _pendingState());
        await setup.update((JournalState current) => _acknowledgedState());
        await setup.close();

        final FileJournalStore store = FileJournalStore(_root);
        await store.load();
        final List<int> damaged = (await _journalFile().readAsBytes()).sublist(
          0,
          9,
        );
        final List<int> backupBytes = await _journalFile(kJournalBackupFileName)
            .readAsBytes();
        await _writeRaw(kJournalFileName, damaged);

        await expectLater(
          store.update(
            (JournalState current) => current.withRecords(
              requests: <RequestRecord>[
                _request(
                  id: 'request-9',
                  status: RequestStatus.abandoned,
                  closedAt: DateTime.utc(2026, 1, 1, 13),
                ),
              ],
            ),
          ),
          throwsA(isA<JournalCorruptedException>()),
        );
        expect(await _journalFile().readAsBytes(), damaged);
        expect(
          await _journalFile(kJournalBackupFileName).readAsBytes(),
          backupBytes,
        );
        await store.close();
      },
    );

    test('a backup that appears over a fresh snapshot is refused', () async {
      final FileJournalStore store = await _open();
      final List<int> backupBytes = _encode(_pendingState(), 1);
      await _writeRaw(kJournalBackupFileName, backupBytes);

      await expectLater(
        store.update((JournalState current) => _pendingState()),
        throwsA(isA<JournalCorruptedException>()),
      );
      expect(
        await _journalFile(kJournalBackupFileName).readAsBytes(),
        backupBytes,
      );
      expect(await _journalFile().exists(), isFalse);
      await store.close();
    });

    test('a damaged backup is replaced by the validated primary', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.update((JournalState current) => _acknowledgedState());
      await setup.close();

      final FileJournalStore store = FileJournalStore(_root);
      await store.load();
      await _writeRaw(kJournalBackupFileName, utf8.encode('{broken'));

      final JournalSnapshot snapshot = await store.update(
        (JournalState current) => current.withRecords(
          requests: <RequestRecord>[
            _request(
              id: 'request-9',
              status: RequestStatus.abandoned,
              closedAt: DateTime.utc(2026, 1, 1, 13),
            ),
          ],
        ),
      );
      expect(snapshot.generation, 3);
      expect(
        JournalCodec.decode(
          await _journalFile(kJournalBackupFileName).readAsBytes(),
        ).generation,
        2,
      );
      await store.close();
    });

    test('a backup contradicting the primary is refused', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.update((JournalState current) => _acknowledgedState());
      await setup.close();

      final FileJournalStore store = FileJournalStore(_root);
      await store.load();
      final List<int> primaryBytes = await _journalFile().readAsBytes();
      final List<int> contradictory = _encode(_pendingState(), 2);
      await _writeRaw(kJournalBackupFileName, contradictory);

      await expectLater(
        store.update((JournalState current) => current),
        throwsA(isA<JournalCorruptedException>()),
      );
      expect(await _journalFile().readAsBytes(), primaryBytes);
      expect(
        await _journalFile(kJournalBackupFileName).readAsBytes(),
        contradictory,
      );
      await store.close();
    });

    test('a fault during recovery does not keep a stale snapshot', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.update((JournalState current) => _acknowledgedState());
      await setup.close();
      await _writeRaw(kJournalFileName, utf8.encode('{broken'));

      bool fired = false;
      final FileJournalStore store = FileJournalStore(
        _root,
        faultInjector: (JournalWritePhase phase) {
          if (!fired && phase == JournalWritePhase.afterPrimaryReplace) {
            fired = true;
            throw _InjectedFault(phase);
          }
        },
      );
      expect((await store.load()).health, JournalHealth.degraded);
      await expectLater(
        store.recoverFromBackup(),
        throwsA(isA<_InjectedFault>()),
      );

      final JournalSnapshot after = await store.load();
      expect(after.health, JournalHealth.healthy);
      expect(after.generation, 2);
      await store.close();
    });

    test('an uncertain commit is not discarded by the next update', () async {
      final FileJournalStore setup = await _open();
      await setup.update((JournalState current) => _pendingState());
      await setup.close();

      bool fired = false;
      final FileJournalStore store = FileJournalStore(
        _root,
        faultInjector: (JournalWritePhase phase) {
          if (!fired && phase == JournalWritePhase.afterPrimaryReplace) {
            fired = true;
            throw _InjectedFault(phase);
          }
        },
      );
      await store.load();
      await expectLater(
        store.update((JournalState current) => _acknowledgedState()),
        throwsA(isA<_InjectedFault>()),
      );

      // No manual reload: the next update must build on the committed
      // acknowledgement, not on the stale pending snapshot.
      final JournalSnapshot after = await store.update(
        (JournalState current) => current.withRecords(
          requests: <RequestRecord>[
            _request(
              id: 'request-9',
              status: RequestStatus.abandoned,
              closedAt: DateTime.utc(2026, 1, 1, 13),
            ),
          ],
        ),
      );
      expect(after.generation, 3);
      expect(
        after.state.candidateById('candidate-1')?.resolution,
        CandidateResolution.accepted,
      );
      expect(after.state.requestById('request-9'), isNotNull);
      await store.close();

      final FileJournalStore reopened = await _open();
      final JournalSnapshot disk = await reopened.load();
      expect(disk.generation, 3);
      expect(
        disk.state.candidateById('candidate-1')?.resolution,
        CandidateResolution.accepted,
      );
      expect(disk.state.requestById('request-9'), isNotNull);
      expect(
        JournalCodec.decode(
          await _journalFile(kJournalBackupFileName).readAsBytes(),
        ).generation,
        2,
      );
      await reopened.close();
    });
  });

  group('lifecycle and diagnostics', () {
    test('operations after close fail and close is idempotent', () async {
      final FileJournalStore store = await _open();
      await store.close();
      await store.close();
      await expectLater(store.load(), throwsStateError);
      await expectLater(
        store.update((JournalState current) => current),
        throwsStateError,
      );
      await expectLater(store.recoverFromBackup(), throwsStateError);
    });

    test('a persistence failure carries no private path', () async {
      final File notADirectory = _journalFile('not-a-directory');
      await notADirectory.writeAsString('x');
      final FileJournalStore store = FileJournalStore(
        Directory(notADirectory.path),
      );
      await expectLater(
        store.load(),
        throwsA(
          isA<JournalPersistenceException>().having(
            (JournalPersistenceException e) => e.message,
            'message',
            isNot(contains(_root.path)),
          ),
        ),
      );
      await store.close();
    });
  });
}
