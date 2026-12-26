import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/journal/file_journal_store.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';
import 'package:picker_recovery/src/media/file_media_store.dart';
import 'package:picker_recovery/src/media/media_exceptions.dart';
import 'package:picker_recovery/src/media/media_store.dart';

import 'support/recovery_fakes.dart';

late Directory _sandbox;
late Directory _mediaRoot;
late Directory _sourceRoot;
late Directory _journalRoot;

String _join(String base, String name) => '$base${Platform.pathSeparator}$name';

List<int> _pattern(int length, {int seed = 0}) => List<int>.generate(
  length,
  (int index) => (index * 31 + seed) % 256,
  growable: false,
);

Future<File> _source(String name, List<int> bytes) async {
  final File file = File(_join(_sourceRoot.path, name));
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

FileMediaStore _store({
  MediaFaultInjector? faults,
  int chunkSize = kMediaCopyChunkSize,
  MediaObjectIdGenerator? ids,
  MediaExclusiveFileCreator? exclusiveFileCreator,
  MediaDirectoryLister? directoryLister,
  MediaTempWriterFactory? tempWriterFactory,
}) => FileMediaStore(
  _mediaRoot,
  faultInjector: faults,
  chunkSize: chunkSize,
  objectIdGenerator: ids,
  exclusiveFileCreator: exclusiveFileCreator,
  directoryLister: directoryLister,
  tempWriterFactory: tempWriterFactory,
);

File _objectFile(String id) => File(
  _join(_join(_mediaRoot.path, kMediaObjectsDirectoryName), '$id.media'),
);

File _mediaFile(StoredMedia media) => File(
  _join(
    _mediaRoot.path,
    media.relativePath.replaceAll('/', Platform.pathSeparator),
  ),
);

Future<bool> _tryLink(String linkPath, String targetPath) async {
  try {
    await Link(linkPath).create(targetPath);
    return true;
  } on FileSystemException {
    return false;
  }
}

final class _InjectedFault implements Exception {
  const _InjectedFault(this.phase);

  final MediaPhase phase;

  @override
  String toString() => 'injected fault at ${phase.name}';
}

bool _sameDirectory(String a, String b) =>
    Platform.isWindows ? a.toLowerCase() == b.toLowerCase() : a == b;

final class _TestWriter implements MediaTempWriter {
  _TestWriter(
    this._file, {
    this.failWriteAfterChunks = -1,
    this.failClose = false,
  });

  final RandomAccessFile _file;
  final int failWriteAfterChunks;
  final bool failClose;
  int _chunks = 0;

  @override
  Future<void> write(List<int> bytes) async {
    _chunks++;
    if (failWriteAfterChunks >= 0 && _chunks > failWriteAfterChunks) {
      throw const FileSystemException('injected write');
    }
    await _file.writeFrom(bytes);
  }

  @override
  Future<void> flush() async {
    await _file.flush();
  }

  @override
  Future<void> close() async {
    await _file.close();
    if (failClose) {
      throw const FileSystemException('injected close');
    }
  }
}

MediaFaultInjector _throwAt(
  MediaPhase target, {
  void Function(MediaPhase phase)? observe,
}) => (MediaPhase phase) {
  observe?.call(phase);
  if (phase == target) {
    throw _InjectedFault(phase);
  }
};

final DateTime _requestedAt = DateTime.utc(2026, 1, 1, 10);
final DateTime _expiresAt = DateTime.utc(2026, 1, 2, 10);
final DateTime _recoveredAt = DateTime.utc(2026, 1, 1, 11);

RequestRecord _request({String id = 'request-1'}) => RequestRecord(
  id: id,
  source: PickSource.gallery,
  context: PickContext(key: 'draft-1/receipt'),
  requestedAt: _requestedAt,
  expiresAt: _expiresAt,
);

CandidateContext _candidateContext({String requestId = 'request-1'}) =>
    CandidateContext(
      requestId: requestId,
      context: PickContext(key: 'draft-1/receipt'),
      requestedAt: _requestedAt,
      expiresAt: _expiresAt,
    );

CandidateRecord _candidate({
  String id = 'candidate-1',
  StoredMedia? media,
  CandidateResolution resolution = CandidateResolution.unresolved,
  DateTime? resolvedAt,
  String? acceptedRequestId,
}) => CandidateRecord(
  id: id,
  recoveredAt: _recoveredAt,
  outcome: CandidateOutcome.candidate,
  contexts: <CandidateContext>[_candidateContext()],
  media: media,
  copyState: media == null ? CopyState.pending : CopyState.complete,
  resolution: resolution,
  resolvedAt: resolvedAt,
  acceptedRequestId: acceptedRequestId,
);

void main() {
  setUp(() async {
    _sandbox = await Directory.systemTemp.createTemp('picker_recovery_media_');
    _mediaRoot = Directory(_join(_sandbox.path, 'media'));
    _sourceRoot = Directory(_join(_sandbox.path, 'source'));
    _journalRoot = Directory(_join(_sandbox.path, 'journal'));
    await _sourceRoot.create();
  });

  tearDown(() async {
    if (await _sandbox.exists()) {
      await _sandbox.delete(recursive: true);
    }
  });

  group('copy', () {
    test('copies the exact bytes and never touches the source', () async {
      final List<int> bytes = _pattern(4097);
      final File source = await _source('upstream-photo.jpg', bytes);
      final FileMediaStore store = _store();

      final StoredMedia media = await store.copyFrom(source.path);
      await store.close();

      expect(media.length, bytes.length);
      expect(
        media.relativePath,
        matches(RegExp(r'^objects/[0-9a-f]{32}\.p1\.media$')),
      );
      expect(media.relativePath, isNot(contains('upstream')));
      expect(await _mediaFile(media).readAsBytes(), bytes);
      expect(await source.readAsBytes(), bytes);
      expect(source.existsSync(), isTrue);
    });

    test('streams a source larger than one chunk', () async {
      final List<int> bytes = _pattern(257);
      final File source = await _source('large.bin', bytes);
      final FileMediaStore store = _store(chunkSize: 3);

      final StoredMedia media = await store.copyFrom(source.path);
      await store.close();

      expect(media.length, bytes.length);
      expect(await _mediaFile(media).readAsBytes(), bytes);
    });

    test('accepts a caller-supplied expected length', () async {
      final List<int> bytes = _pattern(64);
      final File source = await _source('known.bin', bytes);
      final FileMediaStore store = _store();

      final StoredMedia media = await store.copyFrom(
        source.path,
        expectedLength: 64,
      );
      await store.close();

      expect(media.length, 64);
    });

    test('rejects a missing source without creating the root', () async {
      final FileMediaStore store = _store();

      await expectLater(
        store.copyFrom(_join(_sourceRoot.path, 'missing.jpg')),
        throwsA(isA<MediaSourceMissingException>()),
      );
      await store.close();

      expect(await _mediaRoot.exists(), isFalse);
    });

    test('rejects an empty source without creating the root', () async {
      final File source = await _source('empty.jpg', <int>[]);
      final FileMediaStore store = _store();

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaSourceEmptyException>()),
      );
      await store.close();

      expect(await _mediaRoot.exists(), isFalse);
      expect(await source.exists(), isTrue);
    });

    test('rejects a directory source', () async {
      final FileMediaStore store = _store();

      await expectLater(
        store.copyFrom(_sourceRoot.path),
        throwsA(isA<MediaSourceInvalidException>()),
      );
      await store.close();
    });

    test('rejects a symbolic-link source', () async {
      final File source = await _source('real.jpg', _pattern(8));
      final String linkPath = _join(_sourceRoot.path, 'link.jpg');
      if (!await _tryLink(linkPath, source.path)) {
        markTestSkipped('symbolic links are not available on this runner');
        return;
      }
      final FileMediaStore store = _store();

      await expectLater(
        store.copyFrom(linkPath),
        throwsA(isA<MediaSourceInvalidException>()),
      );
      await store.close();

      expect(await source.readAsBytes(), _pattern(8));
    });

    test('rejects a length that differs from the source', () async {
      final File source = await _source('photo.jpg', _pattern(10));
      final FileMediaStore store = _store();

      await expectLater(
        store.copyFrom(source.path, expectedLength: 9),
        throwsA(isA<MediaLengthMismatchException>()),
      );
      await expectLater(
        store.copyFrom(source.path, expectedLength: 11),
        throwsA(isA<MediaLengthMismatchException>()),
      );
      await store.close();

      expect(await _mediaRoot.exists(), isFalse);
    });

    test('a midstream fault leaves no committed or temporary file', () async {
      final File source = await _source('photo.jpg', _pattern(100));
      final FileMediaStore store = _store(
        chunkSize: 7,
        faults: _throwAt(MediaPhase.afterChunk),
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<_InjectedFault>()),
      );
      await store.close();

      final MediaInventory inventory = await _store().inventory();
      expect(inventory.committed, isEmpty);
      expect(inventory.incomplete, 0);
      expect(await source.readAsBytes(), _pattern(100));
    });

    test('a fault before the temporary write changes nothing', () async {
      final File source = await _source('photo.jpg', _pattern(20));
      final FileMediaStore store = _store(
        faults: _throwAt(MediaPhase.beforeTempCreate),
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<_InjectedFault>()),
      );
      await store.close();

      final MediaInventory inventory = await _store().inventory();
      expect(inventory.committed, isEmpty);
      expect(inventory.incomplete, 0);
    });

    test('a fault before the commit removes the reservation', () async {
      final File source = await _source('photo.jpg', _pattern(20));
      final FileMediaStore store = _store(
        faults: _throwAt(MediaPhase.beforeCommit),
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<_InjectedFault>()),
      );
      await store.close();

      final MediaInventory inventory = await _store().inventory();
      expect(inventory.committed, isEmpty);
      expect(inventory.incomplete, 0);
    });

    test('a fault after the rename preserves a complete orphan', () async {
      final List<int> bytes = _pattern(33);
      final File source = await _source('photo.jpg', bytes);
      final FileMediaStore store = _store(
        faults: _throwAt(MediaPhase.afterCommit),
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<_InjectedFault>()),
      );
      await store.close();

      final FileMediaStore reopened = _store();
      final MediaInventory inventory = await reopened.inventory();
      expect(inventory.committed, hasLength(1));
      expect(inventory.incomplete, 0);
      expect(await _mediaFile(inventory.committed.single).readAsBytes(), bytes);
      await reopened.close();
    });

    test('never overwrites an existing destination on retry', () async {
      final List<int> first = _pattern(12, seed: 1);
      final List<int> second = _pattern(12, seed: 2);
      final File source = await _source('photo.jpg', first);
      const String id = '0123456789abcdef0123456789abcdef';
      final FileMediaStore store = _store(ids: () => id);

      final StoredMedia media = await store.copyFrom(source.path);
      final List<int> before = await _mediaFile(media).readAsBytes();
      await _source('photo.jpg', second);

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaDestinationExistsException>()),
      );
      await store.close();

      expect(await _mediaFile(media).readAsBytes(), before);
      final MediaInventory inventory = await _store().inventory();
      expect(inventory.committed, hasLength(1));
      expect(inventory.incomplete, 0);
    });

    test('a failed copy does not block a later copy', () async {
      final List<int> bytes = _pattern(40);
      final File source = await _source('photo.jpg', bytes);
      int faults = 0;
      final FileMediaStore store = _store(
        faults: (MediaPhase phase) {
          if (phase == MediaPhase.afterChunk && faults == 0) {
            faults++;
            throw _InjectedFault(phase);
          }
        },
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<_InjectedFault>()),
      );
      final StoredMedia media = await store.copyFrom(source.path);
      await store.close();

      expect(await _mediaFile(media).readAsBytes(), bytes);
    });

    test('concurrent copies get distinct destinations', () async {
      final List<int> bytes = _pattern(500);
      final File source = await _source('photo.jpg', bytes);
      final FileMediaStore store = _store();

      final List<StoredMedia> results = await Future.wait(<Future<StoredMedia>>[
        store.copyFrom(source.path),
        store.copyFrom(source.path),
      ]);
      await store.close();

      expect(results[0].relativePath, isNot(results[1].relativePath));
      for (final StoredMedia media in results) {
        expect(await _mediaFile(media).readAsBytes(), bytes);
      }
    });

    test('operations after close fail', () async {
      final FileMediaStore store = _store();
      await store.close();

      expect(() => store.inventory(), throwsStateError);
      expect(
        () => store.copyFrom(_join(_sourceRoot.path, 'missing.jpg')),
        throwsStateError,
      );
    });

    test(
      'detects a source that shrinks while streaming',
      () async {
        final List<int> bytes = _pattern(1024);
        final File source = await _source('photo.jpg', bytes);
        bool truncated = false;
        final FileMediaStore store = _store(
          chunkSize: 16,
          faults: (MediaPhase phase) {
            if (phase == MediaPhase.afterChunk && !truncated) {
              truncated = true;
              File(source.path).writeAsBytesSync(<int>[]);
            }
          },
        );

        await expectLater(
          store.copyFrom(source.path),
          throwsA(isA<MediaLengthMismatchException>()),
        );
        await store.close();

        expect((await _store().inventory()).committed, isEmpty);
      },
      skip: Platform.isWindows
          ? 'truncating an open source is not portable on Windows'
          : false,
    );
  });

  group('copy failures', () {
    test('reports a source that disappears after validation', () async {
      final File source = await _source('photo.jpg', _pattern(8));
      final FileMediaStore store = _store(
        faults: (MediaPhase phase) {
          if (phase == MediaPhase.afterSourceOpen) {
            File(source.path).deleteSync();
          }
        },
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaSourceInvalidException>()),
      );
      await store.close();
      expect((await _store().inventory()).committed, isEmpty);
    });

    test('reports a lost temporary file before opening it', () async {
      final File source = await _source('photo.jpg', _pattern(8));
      final FileMediaStore store = _store(
        faults: (MediaPhase phase) {
          if (phase == MediaPhase.afterTempCreate) {
            final Directory incoming = Directory(
              _join(_mediaRoot.path, kMediaIncomingDirectoryName),
            );
            for (final FileSystemEntity entity in incoming.listSync()) {
              final String path = entity.path;
              entity.deleteSync();
              Directory(path).createSync();
            }
          }
        },
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaCopyException>()),
      );
      await store.close();
      final MediaInventory inventory = await _store().inventory();
      expect(inventory.committed, isEmpty);
      expect(inventory.incomplete, 1);
    });

    test('reports a failed commit rename', () async {
      final File source = await _source('photo.jpg', _pattern(8));
      const String id = '0123456789abcdef0123456789abcdef';
      final FileMediaStore store = _store(
        ids: () => id,
        faults: (MediaPhase phase) {
          if (phase == MediaPhase.afterDestinationReserve) {
            // New copies reserve <id>.p1.media (legacy name no longer used).
            final File reservation = File(
              _join(
                _join(_mediaRoot.path, kMediaObjectsDirectoryName),
                '$id.p1.media',
              ),
            );
            reservation.deleteSync();
            Directory(reservation.path).createSync();
          }
        },
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaPersistenceException>()),
      );
      await store.close();
      final MediaInventory inventory = await _store().inventory();
      expect(inventory.committed, isEmpty);
      expect(inventory.incomplete, 1);
    });

    test(
      'reports a lost temporary file before the length check',
      () async {
        final File source = await _source('photo.jpg', _pattern(8));
        final FileMediaStore store = _store(
          faults: (MediaPhase phase) {
            if (phase == MediaPhase.afterFlush) {
              final Directory incoming = Directory(
                _join(_mediaRoot.path, kMediaIncomingDirectoryName),
              );
              for (final FileSystemEntity entity in incoming.listSync()) {
                entity.deleteSync();
              }
            }
          },
        );

        await expectLater(
          store.copyFrom(source.path),
          throwsA(isA<MediaCopyException>()),
        );
        await store.close();
        final MediaInventory inventory = await _store().inventory();
        expect(inventory.committed, isEmpty);
        expect(inventory.incomplete, 0);
      },
      skip: Platform.isWindows
          ? 'deleting an open temporary file is not portable on Windows'
          : false,
    );
  });

  group('I/O failure handling', () {
    test('reports a close-only failure and does not commit', () async {
      final List<int> bytes = _pattern(16);
      final File source = await _source('photo.jpg', bytes);
      bool failClose = true;
      final FileMediaStore store = _store(
        tempWriterFactory: (File file) async {
          final RandomAccessFile handle = await file.open(
            mode: FileMode.writeOnly,
          );
          return _TestWriter(handle, failClose: failClose);
        },
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaCloseException>()),
      );
      final MediaInventory inventory = await _store().inventory();
      expect(inventory.committed, isEmpty);
      expect(inventory.incomplete, 0);

      failClose = false;
      final StoredMedia media = await store.copyFrom(source.path);
      expect(await _mediaFile(media).readAsBytes(), bytes);
      await store.close();
    });

    test('preserves a write failure when close also fails', () async {
      final File source = await _source('photo.jpg', _pattern(16));
      final FileMediaStore store = _store(
        tempWriterFactory: (File file) async {
          final RandomAccessFile handle = await file.open(
            mode: FileMode.writeOnly,
          );
          return _TestWriter(handle, failWriteAfterChunks: 0, failClose: true);
        },
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaCopyException>()),
      );
      await store.close();

      final MediaInventory inventory = await _store().inventory();
      expect(inventory.committed, isEmpty);
      expect(inventory.incomplete, 0);
    });

    test(
      'classifies a non-collision destination error as persistence',
      () async {
        final File source = await _source('photo.jpg', _pattern(8));
        const String id = '0123456789abcdef0123456789abcdef';
        final String objectsPath = _join(
          _mediaRoot.path,
          kMediaObjectsDirectoryName,
        );
        final List<String> attempts = <String>[];
        final FileMediaStore store = _store(
          ids: () => id,
          exclusiveFileCreator: (File file) async {
            if (_sameDirectory(file.parent.path, objectsPath)) {
              attempts.add(file.path);
              throw FileSystemException(
                'denied',
                'C:\\private\\media\\$id.media',
                const OSError('Permission denied', 13),
              );
            }
            await file.create(exclusive: true);
          },
        );

        Object? caught;
        try {
          await store.copyFrom(source.path);
          fail('expected a failure');
        } catch (error) {
          caught = error;
        }
        await store.close();

        expect(caught, isA<MediaPersistenceException>());
        expect(caught.toString(), isNot(contains('private')));
        expect(attempts, hasLength(1));
      },
    );

    test('classifies a non-collision temporary error as persistence', () async {
      final File source = await _source('photo.jpg', _pattern(8));
      final String incomingPath = _join(
        _mediaRoot.path,
        kMediaIncomingDirectoryName,
      );
      final List<String> attempts = <String>[];
      final FileMediaStore store = _store(
        exclusiveFileCreator: (File file) async {
          if (_sameDirectory(file.parent.path, incomingPath)) {
            attempts.add(file.path);
            throw FileSystemException(
              'denied',
              'C:\\private\\incoming.part',
              const OSError('Permission denied', 13),
            );
          }
          await file.create(exclusive: true);
        },
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaPersistenceException>()),
      );
      await store.close();

      expect(attempts, hasLength(1));
    });

    test(
      'treats a typed existing-file exception as a collision on every platform',
      () async {
        final File source = await _source('photo.jpg', _pattern(8));
        final String objectsPath = _join(
          _mediaRoot.path,
          kMediaObjectsDirectoryName,
        );
        const List<String> ids = <String>[
          '00000000000000000000000000000001',
          '00000000000000000000000000000002',
          '00000000000000000000000000000003',
        ];
        int attempts = 0;
        final FileMediaStore store = _store(
          ids: () => ids[attempts < ids.length ? attempts : ids.length - 1],
          exclusiveFileCreator: (File file) async {
            if (_sameDirectory(file.parent.path, objectsPath)) {
              attempts++;
              if (attempts <= 2) {
                // The numeric code alone would be an unrelated error. The
                // typed exception must be recognized on every platform.
                throw PathExistsException(
                  file.path,
                  const OSError('already exists', 5),
                );
              }
            }
            await file.create(exclusive: true);
          },
        );

        final StoredMedia media = await store.copyFrom(source.path);
        await store.close();

        // Each reservation attempt now reserves media + permit (2 creates).
        // Two collisions on the media reservation, then a successful media+permit pair.
        expect(attempts, 4);
        expect(
          media.relativePath,
          '$kMediaObjectsDirectoryName/${ids[2]}$kMediaV1FileSuffix',
        );
      },
    );

    test(
      'restricts numeric collision fallbacks to the host platform',
      () async {
        final File source = await _source('photo.jpg', _pattern(8));
        final String objectsPath = _join(
          _mediaRoot.path,
          kMediaObjectsDirectoryName,
        );
        const String id = '0123456789abcdef0123456789abcdef';

        Future<(int, Object?)> attemptWith(int code) async {
          int attempts = 0;
          final FileMediaStore store = _store(
            ids: () => id,
            exclusiveFileCreator: (File file) async {
              if (_sameDirectory(file.parent.path, objectsPath)) {
                attempts++;
                throw FileSystemException(
                  'injected',
                  file.path,
                  OSError('injected', code),
                );
              }
              await file.create(exclusive: true);
            },
          );
          Object? caught;
          try {
            await store.copyFrom(source.path);
          } catch (error) {
            caught = error;
          }
          await store.close();
          return (attempts, caught);
        }

        if (Platform.isWindows) {
          final (int attempts, Object? error) = await attemptWith(17);
          expect(attempts, 1, reason: '17 is not a Windows collision code');
          expect(error, isA<MediaPersistenceException>());

          final (int retries, Object? exhausted) = await attemptWith(80);
          expect(retries, 8);
          expect(exhausted, isA<MediaDestinationExistsException>());
        } else {
          final (int retries, Object? exhausted) = await attemptWith(17);
          expect(retries, 8, reason: '17 is POSIX EEXIST');
          expect(exhausted, isA<MediaDestinationExistsException>());

          final (int attempts, Object? error) = await attemptWith(80);
          expect(attempts, 1, reason: '80 is not a POSIX collision code');
          expect(error, isA<MediaPersistenceException>());
        }
      },
    );

    test(
      'sanitizes an objects enumeration failure after a partial result',
      () async {
        final List<int> bytes = _pattern(8);
        final File source = await _source('photo.jpg', bytes);
        final FileMediaStore store = _store();
        final StoredMedia media = await store.copyFrom(source.path);
        final String objectsPath = _join(
          _mediaRoot.path,
          kMediaObjectsDirectoryName,
        );
        final FileMediaStore failing = _store(
          directoryLister: (Directory directory) {
            if (!_sameDirectory(directory.path, objectsPath)) {
              return directory.list(followLinks: false);
            }
            return (() async* {
              for (final FileSystemEntity entity in directory.listSync(
                followLinks: false,
              )) {
                yield entity;
              }
              throw FileSystemException(
                'enumeration failed',
                'C:\\private\\secret',
              );
            })();
          },
        );

        Object? caught;
        try {
          await failing.inventory();
          fail('expected a failure');
        } catch (error) {
          caught = error;
        }
        await failing.close();
        await store.close();

        expect(caught, isA<MediaInventoryException>());
        expect(caught.toString(), isNot(contains('private')));
        expect(await _mediaFile(media).exists(), isTrue);
      },
    );

    test('sanitizes an incoming enumeration failure', () async {
      final Directory incoming = Directory(
        _join(_mediaRoot.path, kMediaIncomingDirectoryName),
      );
      await incoming.create(recursive: true);
      final File leftover = File(_join(incoming.path, 'left.part'));
      await leftover.writeAsBytes(_pattern(3));
      final FileMediaStore failing = _store(
        directoryLister: (Directory directory) {
          if (!_sameDirectory(directory.path, incoming.path)) {
            return directory.list(followLinks: false);
          }
          return (() async* {
            yield leftover;
            throw FileSystemException(
              'enumeration failed',
              'C:\\private\\incoming',
            );
          })();
        },
      );

      Object? caught;
      try {
        await failing.inventory();
        fail('expected a failure');
      } catch (error) {
        caught = error;
      }
      await failing.close();

      expect(caught, isA<MediaInventoryException>());
      expect(caught.toString(), isNot(contains('private')));
      expect(await leftover.exists(), isTrue);
    });
  });

  group('configuration', () {
    test('rejects an invalid chunk size', () {
      expect(
        () => FileMediaStore(_mediaRoot, chunkSize: 0),
        throwsArgumentError,
      );
      expect(
        () => FileMediaStore(_mediaRoot, chunkSize: kMediaCopyChunkSize + 1),
        throwsArgumentError,
      );
    });

    test('rejects a negative expected length', () async {
      final File source = await _source('photo.jpg', _pattern(4));
      final FileMediaStore store = _store();

      await expectLater(
        store.copyFrom(source.path, expectedLength: -1),
        throwsArgumentError,
      );
      await store.close();
      expect(await _mediaRoot.exists(), isFalse);
    });

    test('rejects an invalid generated destination id', () async {
      final File source = await _source('photo.jpg', _pattern(4));
      final FileMediaStore store = _store(ids: () => 'not-an-object-id');

      await expectLater(store.copyFrom(source.path), throwsArgumentError);
      await store.close();
    });

    test('rejects a root that is a file', () async {
      final File rootAsFile = File(_join(_sandbox.path, 'root-file'));
      await rootAsFile.writeAsBytes(_pattern(3));
      final File source = await _source('photo.jpg', _pattern(4));
      final FileMediaStore store = FileMediaStore(Directory(rootAsFile.path));

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaRootException>()),
      );
      await expectLater(store.inventory(), throwsA(isA<MediaRootException>()));
      await expectLater(
        store.delete(
          StoredMedia(
            relativePath: 'objects/0123456789abcdef0123456789abcdef.media',
            length: 1,
          ),
        ),
        throwsA(isA<MediaRootException>()),
      );
      await store.close();
    });

    test('reports a media root creation failure', () async {
      final File parent = File(_join(_sandbox.path, 'parent'));
      await parent.writeAsBytes(_pattern(2));
      final File source = await _source('photo.jpg', _pattern(4));
      final FileMediaStore store = FileMediaStore(
        Directory(_join(parent.path, 'child')),
      );

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaPersistenceException>()),
      );
      await store.close();
    });

    test('rejects an objects path that is not a directory', () async {
      await _mediaRoot.create();
      final File objects = File(
        _join(_mediaRoot.path, kMediaObjectsDirectoryName),
      );
      await objects.writeAsBytes(_pattern(2));
      final File source = await _source('photo.jpg', _pattern(4));
      final FileMediaStore store = _store();

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaRootException>()),
      );
      await expectLater(store.inventory(), throwsA(isA<MediaRootException>()));
      await store.close();
    });

    test('rejects an incoming path that is not a directory', () async {
      await _mediaRoot.create();
      final File incoming = File(
        _join(_mediaRoot.path, kMediaIncomingDirectoryName),
      );
      await incoming.writeAsBytes(_pattern(2));
      final File source = await _source('photo.jpg', _pattern(4));
      final FileMediaStore store = _store();

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaRootException>()),
      );
      await expectLater(store.inventory(), throwsA(isA<MediaRootException>()));
      await store.close();
    });

    test('rejects a symbolic-link root', () async {
      final Directory real = Directory(_join(_sandbox.path, 'real-root'));
      await real.create();
      if (!await _tryLink(_mediaRoot.path, real.path)) {
        markTestSkipped('symbolic links are not available on this runner');
        return;
      }
      final File source = await _source('photo.jpg', _pattern(4));
      final FileMediaStore store = _store();

      await expectLater(
        store.copyFrom(source.path),
        throwsA(isA<MediaRootException>()),
      );
      await store.close();
    });
  });

  group('fault phases', () {
    for (final MediaPhase phase in MediaPhase.values) {
      if (phase == MediaPhase.beforeDelete ||
          phase == MediaPhase.beforeRead ||
          phase == MediaPhase.afterRead) {
        continue;
      }
      test('a fault at ${phase.name} leaves a complete state', () async {
        final List<int> bytes = _pattern(37);
        final File source = await _source('photo.jpg', bytes);
        final FileMediaStore store = _store(
          chunkSize: 5,
          faults: _throwAt(phase),
        );

        await expectLater(
          store.copyFrom(source.path),
          throwsA(isA<_InjectedFault>()),
        );
        await store.close();

        final FileMediaStore reopened = _store();
        final MediaInventory inventory = await reopened.inventory();
        await reopened.close();

        if (phase == MediaPhase.afterCommit) {
          expect(inventory.committed, hasLength(1));
          expect(
            await _mediaFile(inventory.committed.single).readAsBytes(),
            bytes,
          );
        } else {
          expect(inventory.committed, isEmpty);
        }
        expect(inventory.incomplete, 0);
        expect(await source.readAsBytes(), bytes);
      });
    }
  });

  group('delete', () {
    test('deletes a committed file and is idempotent', () async {
      final File source = await _source('photo.jpg', _pattern(10));
      final FileMediaStore store = _store();
      final StoredMedia media = await store.copyFrom(source.path);

      expect(
        await store.delete(media),
        const MediaCleanupResult(MediaCleanupOutcome.deleted),
      );
      expect(await _mediaFile(media).exists(), isFalse);
      expect(
        await store.delete(media),
        const MediaCleanupResult(MediaCleanupOutcome.alreadyAbsent),
      );
      await store.close();
    });

    test('refuses a valid path outside the package layout', () async {
      final File unrelated = File(_join(_mediaRoot.path, 'foreign/one.jpg'));
      await unrelated.create(recursive: true);
      await unrelated.writeAsBytes(_pattern(4));
      final FileMediaStore store = _store();

      final MediaCleanupResult result = await store.delete(
        StoredMedia(relativePath: 'foreign/one.jpg', length: 4),
      );
      await store.close();

      expect(result.outcome, MediaCleanupOutcome.refused);
      expect(await unrelated.exists(), isTrue);
    });

    test('refuses a reference whose length does not match', () async {
      final File source = await _source('photo.jpg', _pattern(10));
      final FileMediaStore store = _store();
      final StoredMedia media = await store.copyFrom(source.path);

      final MediaCleanupResult result = await store.delete(
        StoredMedia(relativePath: media.relativePath, length: media.length + 1),
      );
      await store.close();

      expect(result.outcome, MediaCleanupOutcome.refused);
      expect(await _mediaFile(media).exists(), isTrue);
    });

    test('refuses an empty reservation', () async {
      const String id = '0123456789abcdef0123456789abcdef';
      final File reservation = _objectFile(id);
      await reservation.create(recursive: true);
      final FileMediaStore store = _store();

      final MediaCleanupResult result = await store.delete(
        StoredMedia(relativePath: 'objects/$id.media', length: 1),
      );
      await store.close();

      expect(result.outcome, MediaCleanupOutcome.refused);
      expect(await reservation.exists(), isTrue);
    });

    test('refuses a directory at the media path', () async {
      const String id = '0123456789abcdef0123456789abcdef';
      final Directory directory = Directory(
        _join(_join(_mediaRoot.path, kMediaObjectsDirectoryName), '$id.media'),
      );
      await directory.create(recursive: true);
      final FileMediaStore store = _store();

      final MediaCleanupResult result = await store.delete(
        StoredMedia(relativePath: 'objects/$id.media', length: 1),
      );
      await store.close();

      expect(result.outcome, MediaCleanupOutcome.refused);
      expect(await directory.exists(), isTrue);
    });

    test('refuses a symbolic-link media path and keeps its target', () async {
      const String id = '0123456789abcdef0123456789abcdef';
      final File outside = File(_join(_sandbox.path, 'outside.jpg'));
      await outside.writeAsBytes(_pattern(5));
      final String linkPath = _objectFile(id).path;
      await Directory(_join(_mediaRoot.path, kMediaObjectsDirectoryName))
          .create(recursive: true);
      if (!await _tryLink(linkPath, outside.path)) {
        markTestSkipped('symbolic links are not available on this runner');
        return;
      }
      final FileMediaStore store = _store();

      final MediaCleanupResult result = await store.delete(
        StoredMedia(relativePath: 'objects/$id.media', length: 5),
      );
      await store.close();

      expect(result.outcome, MediaCleanupOutcome.refused);
      expect(await outside.readAsBytes(), _pattern(5));
      expect(await Link(linkPath).exists(), isTrue);
    });

    test('refuses a symlinked objects directory and keeps its files', () async {
      const String id = '0123456789abcdef0123456789abcdef';
      final Directory outside = Directory(_join(_sandbox.path, 'outside'));
      await outside.create();
      final File outsideFile = File(_join(outside.path, '$id.media'));
      await outsideFile.writeAsBytes(_pattern(5));
      await _mediaRoot.create();
      if (!await _tryLink(
        _join(_mediaRoot.path, kMediaObjectsDirectoryName),
        outside.path,
      )) {
        markTestSkipped('symbolic links are not available on this runner');
        return;
      }
      final FileMediaStore store = _store();

      final StoredMedia reference = StoredMedia(
        relativePath: 'objects/$id.media',
        length: 5,
      );
      final MediaCleanupResult result = await store.delete(reference);
      await expectLater(
        store.exists(reference),
        throwsA(isA<MediaReferenceException>()),
      );
      await store.close();

      expect(result.outcome, MediaCleanupOutcome.refused);
      expect(await outsideFile.readAsBytes(), _pattern(5));
    });

    test('reports a missing root as already absent', () async {
      final FileMediaStore store = _store();

      final MediaCleanupResult result = await store.delete(
        StoredMedia(
          relativePath: 'objects/0123456789abcdef0123456789abcdef.media',
          length: 1,
        ),
      );
      await store.close();

      expect(result.outcome, MediaCleanupOutcome.alreadyAbsent);
    });

    test('reports a deletion failure and preserves the file', () async {
      final File source = await _source('photo.jpg', _pattern(10));
      final FileMediaStore store = _store(
        faults: (MediaPhase phase) {
          if (phase == MediaPhase.beforeDelete) {
            throw const FileSystemException('injected');
          }
        },
      );
      final StoredMedia media = await store.copyFrom(source.path);

      final MediaCleanupResult result = await store.delete(media);
      await store.close();

      expect(result.outcome, MediaCleanupOutcome.failed);
      expect(await _mediaFile(media).exists(), isTrue);
    });

    test('keeps retained, outstanding and unrelated entries', () async {
      final File source = await _source('photo.jpg', _pattern(10));
      final FileMediaStore store = _store();
      final StoredMedia retained = await store.copyFrom(source.path);
      final StoredMedia outstanding = await store.copyFrom(source.path);
      final StoredMedia confirmed = await store.copyFrom(source.path);
      final File rootSibling = File(_join(_mediaRoot.path, 'notes.txt'));
      await rootSibling.writeAsString('private note');
      final File objectSibling = File(
        _join(
          _join(_mediaRoot.path, kMediaObjectsDirectoryName),
          'unrelated.bin',
        ),
      );
      await objectSibling.writeAsBytes(_pattern(3));
      final File incomingSibling = File(
        _join(
          _join(_mediaRoot.path, kMediaIncomingDirectoryName),
          'left.over.part',
        ),
      );
      await incomingSibling.writeAsBytes(_pattern(3));
      final File journalFile = File(_join(_journalRoot.path, 'journal.json'));
      await journalFile.create(recursive: true);

      expect(
        (await store.delete(confirmed)).outcome,
        MediaCleanupOutcome.deleted,
      );
      await store.close();

      expect(await _mediaFile(retained).exists(), isTrue);
      expect(await _mediaFile(outstanding).exists(), isTrue);
      expect(await rootSibling.exists(), isTrue);
      expect(await objectSibling.exists(), isTrue);
      expect(await incomingSibling.exists(), isTrue);
      expect(await journalFile.exists(), isTrue);
    });

    test('concurrent cleanup deletes once', () async {
      final File source = await _source('photo.jpg', _pattern(10));
      final FileMediaStore store = _store();
      final StoredMedia media = await store.copyFrom(source.path);

      final List<MediaCleanupResult> results = await Future.wait(
        <Future<MediaCleanupResult>>[store.delete(media), store.delete(media)],
      );
      await store.close();

      expect(
        results.map((MediaCleanupResult result) => result.outcome),
        containsAll(<MediaCleanupOutcome>[
          MediaCleanupOutcome.deleted,
          MediaCleanupOutcome.alreadyAbsent,
        ]),
      );
    });
  });

  group('exists', () {
    test('is false for a missing owned name', () async {
      final FileMediaStore store = _store();
      expect(
        await store.exists(
          StoredMedia(
            relativePath: 'objects/0123456789abcdef0123456789abcdef.media',
            length: 1,
          ),
        ),
        isFalse,
      );
      await store.close();
    });

    test('is true after a copy', () async {
      final File source = await _source('photo.jpg', _pattern(10));
      final FileMediaStore store = _store();
      final StoredMedia media = await store.copyFrom(source.path);

      expect(await store.exists(media), isTrue);
      await store.close();
    });

    test('throws for an untrusted reference', () async {
      final File unrelated = File(_join(_mediaRoot.path, 'foreign/one.jpg'));
      await unrelated.create(recursive: true);
      await unrelated.writeAsBytes(_pattern(4));
      final FileMediaStore store = _store();

      await expectLater(
        store.exists(StoredMedia(relativePath: 'foreign/one.jpg', length: 4)),
        throwsA(isA<MediaReferenceException>()),
      );
      expect(
        await store.exists(
          StoredMedia(
            relativePath: 'objects/0123456789abcdef0123456789abcdef.media',
            length: 1,
          ),
        ),
        isFalse,
      );
      await store.close();
    });

    test('throws for a length mismatch', () async {
      final File source = await _source('photo.jpg', _pattern(10));
      final FileMediaStore store = _store();
      final StoredMedia media = await store.copyFrom(source.path);

      await expectLater(
        store.exists(
          StoredMedia(
            relativePath: media.relativePath,
            length: media.length + 1,
          ),
        ),
        throwsA(isA<MediaReferenceException>()),
      );
      await store.close();
    });
  });

  group('read', () {
    test('returns the durable bytes after the source is removed', () async {
      final List<int> bytes = _pattern(37);
      final File source = await _source('photo.jpg', bytes);
      final FileMediaStore store = _store();
      final StoredMedia media = await store.copyFrom(source.path);
      await source.delete();

      expect(await store.read(media), bytes);
      await store.close();
    });

    test('rejects a foreign layout and a missing owned name', () async {
      final FileMediaStore store = _store();

      await expectLater(
        store.read(StoredMedia(relativePath: 'foreign/one.jpg', length: 1)),
        throwsA(isA<MediaReferenceException>()),
      );
      await expectLater(
        store.read(
          StoredMedia(
            relativePath: 'objects/0123456789abcdef0123456789abcdef.media',
            length: 1,
          ),
        ),
        throwsA(isA<MediaReferenceException>()),
      );
      await store.close();
    });

    test('rejects a length mismatch', () async {
      final File source = await _source('photo.jpg', _pattern(10));
      final FileMediaStore store = _store();
      final StoredMedia media = await store.copyFrom(source.path);

      await expectLater(
        store.read(
          StoredMedia(
            relativePath: media.relativePath,
            length: media.length + 1,
          ),
        ),
        throwsA(isA<MediaReferenceException>()),
      );
      await store.close();
    });

    test('rejects a directory at the media path', () async {
      const String id = '0123456789abcdef0123456789abcdef';
      await Directory(
        _join(_join(_mediaRoot.path, kMediaObjectsDirectoryName), '$id.media'),
      ).create(recursive: true);
      final FileMediaStore store = _store();

      await expectLater(
        store.read(StoredMedia(relativePath: 'objects/$id.media', length: 1)),
        throwsA(isA<MediaReferenceException>()),
      );
      await store.close();
    });

    test('rejects a symbolic-link media path', () async {
      const String id = '0123456789abcdef0123456789abcdef';
      final File outside = File(_join(_sandbox.path, 'outside-read.jpg'));
      await outside.writeAsBytes(_pattern(5));
      await Directory(_join(_mediaRoot.path, kMediaObjectsDirectoryName))
          .create(recursive: true);
      if (!await _tryLink(_objectFile(id).path, outside.path)) {
        markTestSkipped('symbolic links are not available on this runner');
        return;
      }
      final FileMediaStore store = _store();

      await expectLater(
        store.read(StoredMedia(relativePath: 'objects/$id.media', length: 5)),
        throwsA(isA<MediaReferenceException>()),
      );
      await store.close();
    });

    test('rejects a symlinked objects directory', () async {
      const String id = '0123456789abcdef0123456789abcdef';
      final Directory outside = Directory(_join(_sandbox.path, 'outside-read'));
      await outside.create();
      await File(_join(outside.path, '$id.media')).writeAsBytes(_pattern(5));
      await _mediaRoot.create();
      if (!await _tryLink(
        _join(_mediaRoot.path, kMediaObjectsDirectoryName),
        outside.path,
      )) {
        markTestSkipped('symbolic links are not available on this runner');
        return;
      }
      final FileMediaStore store = _store();

      await expectLater(
        store.read(StoredMedia(relativePath: 'objects/$id.media', length: 5)),
        throwsA(isA<MediaReferenceException>()),
      );
      await store.close();
    });

    test('a denied read is not readable even though exists matches', () async {
      final File source = await _source('photo.jpg', _pattern(9));
      final FileMediaStore store = _store();
      final StoredMedia media = await store.copyFrom(source.path);
      final File file = _mediaFile(media);
      final bool denied = await denyRead(file);
      addTearDown(() => restoreRead(file));
      if (!denied) {
        markTestSkipped('read permission cannot be denied on this host');
        return;
      }

      expect(await store.exists(media), isTrue);
      expect(await store.canRead(media), isFalse);
      await expectLater(
        store.read(media),
        throwsA(isA<MediaReferenceException>()),
      );
      await store.close();
    });

    test('a fault at a read phase leaves the file intact', () async {
      final List<int> bytes = _pattern(37);
      final File source = await _source('photo.jpg', bytes);
      bool fail = false;
      final FileMediaStore store = _store(
        faults: (MediaPhase phase) {
          if (fail &&
              (phase == MediaPhase.beforeRead ||
                  phase == MediaPhase.afterRead)) {
            throw _InjectedFault(phase);
          }
        },
      );
      final StoredMedia media = await store.copyFrom(source.path);

      fail = true;
      await expectLater(store.read(media), throwsA(isA<_InjectedFault>()));
      await expectLater(store.canRead(media), throwsA(isA<_InjectedFault>()));
      fail = false;

      expect(await store.read(media), bytes);
      await store.close();
    });

    test('an unreadable owner identity is a root error', () async {
      final FileMediaStore store = _store();
      await store.ownershipId();
      final File ownerFile = File(_join(_mediaRoot.path, kMediaOwnerFileName));
      final bool denied = await denyRead(ownerFile);
      addTearDown(() => restoreRead(ownerFile));
      if (!denied) {
        markTestSkipped('read permission cannot be denied on this host');
        return;
      }
      final FileMediaStore reopened = _store();

      await expectLater(
        reopened.ownershipId(),
        throwsA(isA<MediaRootException>()),
      );
      await reopened.close();
      await store.close();
    });

    test('an owner identity that is not a regular file is refused', () async {
      await Directory(_join(_mediaRoot.path, kMediaOwnerFileName))
          .create(recursive: true);
      final FileMediaStore store = _store();

      await expectLater(
        store.ownershipId(),
        throwsA(isA<MediaRootException>()),
      );
      await store.close();
    });
  });

  group('inventory', () {
    test('is empty for a missing or empty root', () async {
      final FileMediaStore store = _store();
      expect((await store.inventory()).isEmpty, isTrue);
      await _mediaRoot.create();
      expect((await store.inventory()).isEmpty, isTrue);
      await store.close();
    });

    test('distinguishes committed files from incomplete entries', () async {
      final File source = await _source('photo.jpg', _pattern(10));
      final FileMediaStore store = _store();
      final StoredMedia media = await store.copyFrom(source.path);
      final File incoming = File(
        _join(_join(_mediaRoot.path, kMediaIncomingDirectoryName), 'x.part'),
      );
      await incoming.writeAsBytes(_pattern(2));
      const String reservationId = 'fedcba9876543210fedcba9876543210';
      await _objectFile(reservationId).create();
      final File unrelated = File(_join(_mediaRoot.path, 'notes.txt'));
      await unrelated.writeAsString('note');

      final MediaInventory inventory = await store.inventory();
      await store.close();

      expect(inventory.committed, <StoredMedia>[media]);
      expect(inventory.incomplete, 2);
    });

    test('does not treat a symbolic link as committed media', () async {
      const String id = '0123456789abcdef0123456789abcdef';
      final File outside = File(_join(_sandbox.path, 'outside.jpg'));
      await outside.writeAsBytes(_pattern(5));
      await Directory(_join(_mediaRoot.path, kMediaObjectsDirectoryName))
          .create(recursive: true);
      if (!await _tryLink(_objectFile(id).path, outside.path)) {
        markTestSkipped('symbolic links are not available on this runner');
        return;
      }
      final FileMediaStore store = _store();

      final MediaInventory inventory = await store.inventory();
      await store.close();

      expect(inventory.committed, isEmpty);
      expect(inventory.incomplete, 1);
      expect(await outside.readAsBytes(), _pattern(5));
    });
  });

  group('cross-store references', () {
    test('a reference from one root is refused by another root', () async {
      final Directory rootA = Directory(_join(_sandbox.path, 'media_a'));
      final Directory rootB = Directory(_join(_sandbox.path, 'media_b'));
      const String id = '0123456789abcdef0123456789abcdef';
      final List<int> bytesA = _pattern(16, seed: 11);
      final List<int> bytesB = _pattern(16, seed: 29);
      final File sourceA = await _source('a.jpg', bytesA);
      final File sourceB = await _source('b.jpg', bytesB);
      final FileMediaStore storeA = FileMediaStore(
        rootA,
        objectIdGenerator: () => id,
      );
      final FileMediaStore storeB = FileMediaStore(
        rootB,
        objectIdGenerator: () => id,
      );
      final StoredMedia fromA = await storeA.copyFrom(sourceA.path);
      final StoredMedia fromB = await storeB.copyFrom(sourceB.path);

      // Same valid relative path and length, different bytes.
      expect(fromA.relativePath, fromB.relativePath);
      expect(fromA.length, fromB.length);
      expect(await storeB.read(fromB), bytesB);
      await expectLater(
        storeB.read(fromA),
        throwsA(isA<MediaReferenceException>()),
      );
      await storeA.close();
      await storeB.close();
    });
  });

  group('journal integration', () {
    test('persists and reopens a completed media reference', () async {
      final List<int> bytes = _pattern(128);
      final File source = await _source('photo.jpg', bytes);
      final FileMediaStore mediaStore = _store();
      final StoredMedia media = await mediaStore.copyFrom(source.path);

      final FileJournalStore journal = FileJournalStore(_journalRoot);
      await journal.load();
      await journal.update(
        (JournalState current) => current.withRecords(
          requests: <RequestRecord>[_request()],
          candidates: <CandidateRecord>[_candidate(media: media)],
        ),
      );
      await journal.close();
      await mediaStore.close();

      final FileJournalStore reopenedJournal = FileJournalStore(_journalRoot);
      final snapshot = await reopenedJournal.load();
      final FileMediaStore reopenedMedia = _store();
      final CandidateRecord? candidate = snapshot.state.candidateById(
        'candidate-1',
      );

      expect(candidate, isNotNull);
      expect(candidate!.media, media);
      expect(candidate.copyState, CopyState.complete);
      expect(await reopenedMedia.exists(media), isTrue);
      expect(await _mediaFile(media).readAsBytes(), bytes);

      await reopenedMedia.close();
      await reopenedJournal.close();
    });

    test('a restart after the rename but before the journal update keeps an '
        'unreferenced copy', () async {
      final List<int> bytes = _pattern(64);
      final File source = await _source('photo.jpg', bytes);
      final FileMediaStore first = _store(
        faults: _throwAt(MediaPhase.afterCommit),
      );

      await expectLater(
        first.copyFrom(source.path),
        throwsA(isA<_InjectedFault>()),
      );
      await first.close();

      final FileMediaStore afterRestart = _store();
      final MediaInventory inventory = await afterRestart.inventory();
      final FileJournalStore journal = FileJournalStore(_journalRoot);
      final snapshot = await journal.load();

      expect(inventory.committed, hasLength(1));
      expect(snapshot.state.candidates, isEmpty);
      final StoredMedia orphan = inventory.committed.single;
      expect(await _mediaFile(orphan).readAsBytes(), bytes);
      final String ownerId = await afterRestart.ownershipId();
      final StoredMedia ownedOrphan = StoredMedia(
        relativePath: orphan.relativePath,
        length: orphan.length,
        ownerId: ownerId,
      );

      final StoredMedia referenced = await afterRestart.copyFrom(source.path);
      expect(referenced.relativePath, isNot(orphan.relativePath));
      await journal.update(
        (JournalState current) => current.withRecords(
          requests: <RequestRecord>[_request()],
          candidates: <CandidateRecord>[_candidate(media: referenced)],
        ),
      );
      expect((await afterRestart.inventory()).committed, hasLength(2));

      expect(
        (await afterRestart.delete(ownedOrphan)).outcome,
        MediaCleanupOutcome.deleted,
      );
      expect(await _mediaFile(referenced).exists(), isTrue);
      await journal.close();
      await afterRestart.close();
    });

    test('retained media survives a journal restart', () async {
      final List<int> bytes = _pattern(32);
      final File source = await _source('photo.jpg', bytes);
      final FileMediaStore mediaStore = _store();
      final StoredMedia media = await mediaStore.copyFrom(source.path);
      final DateTime resolvedAt = DateTime.utc(2026, 1, 1, 12);

      final FileJournalStore journal = FileJournalStore(_journalRoot);
      await journal.load();
      await journal.update(
        (JournalState current) => current.withRecords(
          requests: <RequestRecord>[_request()],
          candidates: <CandidateRecord>[
            _candidate(
              media: media,
              resolution: CandidateResolution.retained,
              resolvedAt: resolvedAt,
            ),
          ],
        ),
      );
      await journal.close();
      await mediaStore.close();

      final FileJournalStore reopenedJournal = FileJournalStore(_journalRoot);
      final snapshot = await reopenedJournal.load();
      final FileMediaStore reopenedMedia = _store();

      expect(
        snapshot.state.candidateById('candidate-1')!.resolution,
        CandidateResolution.retained,
      );
      expect(await reopenedMedia.exists(media), isTrue);
      expect(await _mediaFile(media).readAsBytes(), bytes);

      await reopenedMedia.close();
      await reopenedJournal.close();
    });
  });
}
