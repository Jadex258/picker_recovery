import 'dart:io';
import 'dart:math';

import '../media.dart';
import 'media_exceptions.dart';
import 'media_store.dart';

/// Directory under the media root that holds committed files.
const String kMediaObjectsDirectoryName = 'objects';

/// Directory under the media root that holds temporary copies.
const String kMediaIncomingDirectoryName = 'incoming';

/// Suffix of a committed media file.
const String kMediaFileSuffix = '.media';

/// Suffix of a temporary media copy.
const String kMediaTempFileSuffix = '.part';

/// Default maximum bytes read or written per chunk during a copy.
const int kMediaCopyChunkSize = 64 * 1024;

/// Generates the opaque name of one committed media object.
///
/// The value must be 32 lowercase hexadecimal characters. Tests inject a fixed
/// or colliding generator; production uses a cryptographically secure random
/// value and never derives the name from a source filename, label, request id
/// or draft key.
typedef MediaObjectIdGenerator = String Function();

/// A boundary in the media copy or cleanup protocol, used for deterministic
/// fault injection in tests.
enum MediaPhase {
  /// Before the source is inspected.
  beforeSourceOpen,

  /// After the source was validated and its length was read.
  afterSourceOpen,

  /// Before the temporary file is created.
  beforeTempCreate,

  /// After the temporary file was created.
  afterTempCreate,

  /// After one chunk was written.
  afterChunk,

  /// After the temporary file was flushed.
  afterFlush,

  /// After the copied byte count was verified.
  afterLengthCheck,

  /// Before a committed destination name is reserved.
  beforeDestinationReserve,

  /// After a committed destination name is reserved.
  afterDestinationReserve,

  /// Before the flushed temporary file replaces the reservation.
  beforeCommit,

  /// After the temporary file replaced the reservation.
  ///
  /// A fault here leaves a complete, unreferenced committed file. It is
  /// preserved for reconciliation and is never attached by guesswork.
  afterCommit,

  /// Before a verified file is deleted.
  beforeDelete,
}

/// Receives media protocol boundaries. Tests throw to simulate an interruption.
typedef MediaFaultInjector = void Function(MediaPhase phase);

/// File-backed [MediaStore].
///
/// Layout under the supplied root:
///
/// | Name | Purpose |
/// | --- | --- |
/// | `objects/<32 hex>.media` | Committed media |
/// | `incoming/<32 hex>.part` | Temporary copy |
///
/// A committed file is written as a zero-length reservation, then replaced by
/// the flushed temporary file. The reservation therefore makes the final name
/// exclusive without ever truncating an existing file. A zero-length
/// package-named file is an incomplete reservation, never valid media: an
/// empty source is rejected.
///
/// Single owner: one store instance per root. Operations on that instance are
/// serialized, but there is no cross-process or cross-isolate lock. The media
/// root and the journal root are independent; one never authorizes action in
/// the other.
///
/// Platform limits:
///
/// - Dart exposes no directory fsync. A rename is atomic only as far as the
///   operating system and filesystem provide it; power-loss durability beyond
///   that is not promised.
/// - Validation and deletion are separate file operations. Another writer can
///   change the path between them if it breaks the single-owner rule.
/// - On Windows, deleting a file that another handle has open fails. On POSIX
///   filesystems it normally succeeds.
/// - Hard links are not detectable by path resolution. A hard link inside the
///   root is treated as package-owned if its type, path and length match.
/// - No image format, checksum or content authenticity is verified. Only the
///   byte count and the confinement of the path are checked.
final class FileMediaStore implements MediaStore {
  /// Creates a store over one private media root.
  ///
  /// [faultInjector], [chunkSize] and [objectIdGenerator] are for tests only.
  /// The root must be a real directory or a path that can become one; it must
  /// not be a symbolic link.
  FileMediaStore(
    this.directory, {
    this.faultInjector,
    this.chunkSize = kMediaCopyChunkSize,
    this.objectIdGenerator,
  }) {
    if (chunkSize < 1 || chunkSize > kMediaCopyChunkSize) {
      throw ArgumentError(
        'chunkSize must be between 1 and $kMediaCopyChunkSize bytes',
      );
    }
  }

  /// The supplied private media root.
  final Directory directory;

  /// Optional test-only fault injector.
  final MediaFaultInjector? faultInjector;

  /// Maximum bytes held per read or write during a copy.
  final int chunkSize;

  /// Optional test-only destination name generator.
  final MediaObjectIdGenerator? objectIdGenerator;

  final Random _random = Random.secure();
  Future<void> _tail = Future<void>.value();
  bool _closed = false;

  static final RegExp _objectIdPattern = RegExp(r'^[0-9a-f]{32}$');

  @override
  Future<StoredMedia> copyFrom(String sourcePath, {int? expectedLength}) =>
      _serialized(() async {
        _checkOpen();
        if (expectedLength != null && expectedLength < 0) {
          throw ArgumentError('expectedLength must not be negative');
        }
        _fault(MediaPhase.beforeSourceOpen);

        final File source = File(sourcePath);
        final FileSystemEntityType sourceType = await FileSystemEntity.type(
          sourcePath,
          followLinks: false,
        );
        if (sourceType == FileSystemEntityType.notFound) {
          throw const MediaSourceMissingException();
        }
        if (sourceType != FileSystemEntityType.file) {
          throw const MediaSourceInvalidException();
        }

        final int sourceLength;
        try {
          sourceLength = await source.length();
        } on FileSystemException {
          throw const MediaSourceInvalidException();
        }
        if (sourceLength == 0) {
          throw const MediaSourceEmptyException();
        }
        if (expectedLength != null && sourceLength != expectedLength) {
          throw const MediaLengthMismatchException();
        }
        _fault(MediaPhase.afterSourceOpen);

        await _ensureRoot();
        File? temp;
        File? reservation;
        bool committed = false;
        try {
          _fault(MediaPhase.beforeTempCreate);
          temp = await _createTempFile();
          _fault(MediaPhase.afterTempCreate);

          final int copied = await _streamSource(source, temp, sourceLength);
          if (copied != sourceLength) {
            throw const MediaLengthMismatchException();
          }
          final int writtenLength;
          try {
            writtenLength = await temp.length();
          } on FileSystemException {
            throw const MediaCopyException();
          }
          if (writtenLength != copied) {
            throw const MediaCopyException();
          }
          _fault(MediaPhase.afterLengthCheck);

          _fault(MediaPhase.beforeDestinationReserve);
          final _Reservation reserved = await _reserveDestination();
          reservation = reserved.file;
          _fault(MediaPhase.afterDestinationReserve);

          _fault(MediaPhase.beforeCommit);
          try {
            await temp.rename(reservation.path);
          } on FileSystemException {
            throw const MediaPersistenceException();
          }
          committed = true;
          _fault(MediaPhase.afterCommit);

          return StoredMedia(
            relativePath: reserved.relativePath,
            length: copied,
          );
        } finally {
          if (!committed) {
            if (temp != null) {
              await _deleteQuietly(temp);
            }
            if (reservation != null) {
              await _deleteQuietly(reservation);
            }
          }
        }
      });

  @override
  Future<MediaCleanupResult> delete(StoredMedia media) => _serialized(() async {
    _checkOpen();
    final _MediaLayout? layout = _layoutOf(media);
    if (layout == null) {
      return const MediaCleanupResult(MediaCleanupOutcome.refused);
    }
    try {
      _fault(MediaPhase.beforeDelete);
    } on FileSystemException {
      return const MediaCleanupResult(MediaCleanupOutcome.failed);
    }
    final _MediaState state = await _inspect(media, layout);
    switch (state) {
      case _MediaMissing():
        return const MediaCleanupResult(MediaCleanupOutcome.alreadyAbsent);
      case _MediaRefused():
        return const MediaCleanupResult(MediaCleanupOutcome.refused);
      case _MediaUnreadable():
        return const MediaCleanupResult(MediaCleanupOutcome.failed);
      case _MediaValid(:final File file):
        try {
          await file.delete();
        } on FileSystemException {
          return const MediaCleanupResult(MediaCleanupOutcome.failed);
        }
        return const MediaCleanupResult(MediaCleanupOutcome.deleted);
    }
  });

  @override
  Future<bool> exists(StoredMedia media) => _serialized(() async {
    _checkOpen();
    final _MediaLayout? layout = _layoutOf(media);
    if (layout == null) {
      throw const MediaReferenceException();
    }
    final _MediaState state = await _inspect(media, layout);
    switch (state) {
      case _MediaMissing():
        return false;
      case _MediaValid():
        return true;
      case _MediaRefused():
      case _MediaUnreadable():
        throw const MediaReferenceException();
    }
  });

  @override
  Future<MediaInventory> inventory() => _serialized(() async {
    _checkOpen();
    final FileSystemEntityType rootType = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (rootType == FileSystemEntityType.notFound) {
      return MediaInventory(committed: const <StoredMedia>[], incomplete: 0);
    }
    if (rootType != FileSystemEntityType.directory) {
      throw const MediaRootException();
    }

    final String canonicalRoot;
    try {
      canonicalRoot = await directory.resolveSymbolicLinks();
    } on FileSystemException {
      throw const MediaRootException();
    }

    final List<StoredMedia> committed = <StoredMedia>[];
    int incomplete = 0;
    final Directory objects = Directory(
      _join(directory.path, kMediaObjectsDirectoryName),
    );
    final FileSystemEntityType objectsType = await FileSystemEntity.type(
      objects.path,
      followLinks: false,
    );
    if (objectsType == FileSystemEntityType.directory) {
      final String canonicalObjects;
      try {
        canonicalObjects = await objects.resolveSymbolicLinks();
      } on FileSystemException {
        throw const MediaRootException();
      }
      if (!_samePath(
        canonicalObjects,
        _join(canonicalRoot, kMediaObjectsDirectoryName),
      )) {
        throw const MediaRootException();
      }
      await for (final FileSystemEntity entity in objects.list(
        followLinks: false,
      )) {
        final String name = _basename(entity.path);
        if (!_isObjectFileName(name)) {
          continue;
        }
        final FileSystemEntityType type = await FileSystemEntity.type(
          entity.path,
          followLinks: false,
        );
        if (type != FileSystemEntityType.file) {
          incomplete++;
          continue;
        }
        final int length;
        try {
          length = await File(entity.path).length();
        } on FileSystemException {
          incomplete++;
          continue;
        }
        if (length <= 0) {
          incomplete++;
          continue;
        }
        committed.add(
          StoredMedia(
            relativePath: '$kMediaObjectsDirectoryName/$name',
            length: length,
          ),
        );
      }
    } else if (objectsType != FileSystemEntityType.notFound) {
      throw const MediaRootException();
    }

    final Directory incoming = Directory(
      _join(directory.path, kMediaIncomingDirectoryName),
    );
    final FileSystemEntityType incomingType = await FileSystemEntity.type(
      incoming.path,
      followLinks: false,
    );
    if (incomingType == FileSystemEntityType.directory) {
      final String canonicalIncoming;
      try {
        canonicalIncoming = await incoming.resolveSymbolicLinks();
      } on FileSystemException {
        throw const MediaRootException();
      }
      if (!_samePath(
        canonicalIncoming,
        _join(canonicalRoot, kMediaIncomingDirectoryName),
      )) {
        throw const MediaRootException();
      }
      await for (final FileSystemEntity _ in incoming.list(
        followLinks: false,
      )) {
        incomplete++;
      }
    } else if (incomingType != FileSystemEntityType.notFound) {
      throw const MediaRootException();
    }

    committed.sort(
      (StoredMedia a, StoredMedia b) =>
          a.relativePath.compareTo(b.relativePath),
    );
    return MediaInventory(committed: committed, incomplete: incomplete);
  });

  @override
  Future<void> close() => _serialized(() async {
    _closed = true;
  });

  Future<T> _serialized<T>(Future<T> Function() action) {
    final Future<T> result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void _checkOpen() {
    if (_closed) {
      throw StateError('media store is closed');
    }
  }

  void _fault(MediaPhase phase) => faultInjector?.call(phase);

  Future<void> _ensureRoot() async {
    final FileSystemEntityType rootType = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (rootType == FileSystemEntityType.notFound) {
      try {
        await directory.create(recursive: true);
      } on FileSystemException {
        throw const MediaPersistenceException();
      }
    } else if (rootType != FileSystemEntityType.directory) {
      throw const MediaRootException();
    }
    for (final String name in <String>[
      kMediaObjectsDirectoryName,
      kMediaIncomingDirectoryName,
    ]) {
      await _ensureOwnedDirectory(name);
    }
  }

  Future<void> _ensureOwnedDirectory(String name) async {
    final Directory child = Directory(_join(directory.path, name));
    final FileSystemEntityType type = await FileSystemEntity.type(
      child.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      try {
        await child.create();
      } on FileSystemException {
        throw const MediaPersistenceException();
      }
    } else if (type != FileSystemEntityType.directory) {
      throw const MediaRootException();
    }

    final String canonicalRoot;
    final String canonicalChild;
    try {
      canonicalRoot = await directory.resolveSymbolicLinks();
      canonicalChild = await child.resolveSymbolicLinks();
    } on FileSystemException {
      throw const MediaRootException();
    }
    if (!_samePath(canonicalChild, _join(canonicalRoot, name))) {
      throw const MediaRootException();
    }
  }

  Future<File> _createTempFile() async {
    final Directory incoming = Directory(
      _join(directory.path, kMediaIncomingDirectoryName),
    );
    for (int attempt = 0; attempt < 8; attempt++) {
      final File file = File(
        _join(incoming.path, '${_randomId()}$kMediaTempFileSuffix'),
      );
      try {
        await file.create(exclusive: true);
        return file;
      } on FileSystemException {
        continue;
      }
    }
    throw const MediaPersistenceException();
  }

  Future<_Reservation> _reserveDestination() async {
    final Directory objects = Directory(
      _join(directory.path, kMediaObjectsDirectoryName),
    );
    for (int attempt = 0; attempt < 8; attempt++) {
      final String id = _nextObjectId();
      final String name = '$id$kMediaFileSuffix';
      final File file = File(_join(objects.path, name));
      try {
        await file.create(exclusive: true);
        return _Reservation(
          file: file,
          relativePath: '$kMediaObjectsDirectoryName/$name',
        );
      } on FileSystemException {
        continue;
      }
    }
    throw const MediaDestinationExistsException();
  }

  String _nextObjectId() {
    final String id = objectIdGenerator?.call() ?? _randomId();
    if (!_objectIdPattern.hasMatch(id)) {
      throw ArgumentError(
        'objectIdGenerator must return 32 lowercase hexadecimal characters',
      );
    }
    return id;
  }

  String _randomId() {
    final StringBuffer buffer = StringBuffer();
    for (int index = 0; index < 16; index++) {
      buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  Future<int> _streamSource(File source, File temp, int sourceLength) async {
    final RandomAccessFile input = await _openSource(source);
    RandomAccessFile? output;
    try {
      output = await _openTemp(temp);
      int copied = 0;
      while (true) {
        final List<int> chunk;
        try {
          chunk = await input.read(chunkSize);
        } on FileSystemException {
          throw const MediaCopyException();
        }
        if (chunk.isEmpty) {
          break;
        }
        copied += chunk.length;
        if (copied > sourceLength) {
          throw const MediaLengthMismatchException();
        }
        try {
          await output.writeFrom(chunk);
        } on FileSystemException {
          throw const MediaCopyException();
        }
        _fault(MediaPhase.afterChunk);
      }
      try {
        await output.flush();
      } on FileSystemException {
        throw const MediaCopyException();
      }
      _fault(MediaPhase.afterFlush);
      return copied;
    } finally {
      if (output != null) {
        try {
          await output.close();
        } on FileSystemException {
          // The copy result is already decided; a close failure is reported
          // through the length check that follows in the caller.
        }
      }
      try {
        await input.close();
      } on FileSystemException {
        // The source handle is released on a best-effort basis.
      }
    }
  }

  Future<RandomAccessFile> _openSource(File source) async {
    try {
      return await source.open(mode: FileMode.read);
    } on FileSystemException {
      throw const MediaSourceInvalidException();
    }
  }

  Future<RandomAccessFile> _openTemp(File temp) async {
    try {
      return await temp.open(mode: FileMode.writeOnly);
    } on FileSystemException {
      throw const MediaCopyException();
    }
  }

  _MediaLayout? _layoutOf(StoredMedia media) {
    final List<String> segments = media.relativePath.split('/');
    if (segments.length != 2 || segments.first != kMediaObjectsDirectoryName) {
      return null;
    }
    final String name = segments.last;
    if (!name.endsWith(kMediaFileSuffix)) {
      return null;
    }
    final String id = name.substring(0, name.length - kMediaFileSuffix.length);
    if (!_objectIdPattern.hasMatch(id)) {
      return null;
    }
    return _MediaLayout(id);
  }

  bool _isObjectFileName(String name) {
    if (!name.endsWith(kMediaFileSuffix)) {
      return false;
    }
    final String id = name.substring(0, name.length - kMediaFileSuffix.length);
    return _objectIdPattern.hasMatch(id);
  }

  Future<_MediaState> _inspect(StoredMedia media, _MediaLayout layout) async {
    final FileSystemEntityType rootType = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (rootType == FileSystemEntityType.notFound) {
      return const _MediaMissing();
    }
    if (rootType != FileSystemEntityType.directory) {
      throw const MediaRootException();
    }

    final String canonicalRoot;
    try {
      canonicalRoot = await directory.resolveSymbolicLinks();
    } on FileSystemException {
      throw const MediaRootException();
    }

    final Directory objects = Directory(
      _join(directory.path, kMediaObjectsDirectoryName),
    );
    final FileSystemEntityType objectsType = await FileSystemEntity.type(
      objects.path,
      followLinks: false,
    );
    if (objectsType == FileSystemEntityType.notFound) {
      return const _MediaMissing();
    }
    if (objectsType != FileSystemEntityType.directory) {
      return const _MediaRefused();
    }

    final String canonicalObjects;
    try {
      canonicalObjects = await objects.resolveSymbolicLinks();
    } on FileSystemException {
      return const _MediaUnreadable();
    }
    if (!_samePath(
      canonicalObjects,
      _join(canonicalRoot, kMediaObjectsDirectoryName),
    )) {
      return const _MediaRefused();
    }

    final File file = File(
      _join(objects.path, '${layout.id}$kMediaFileSuffix'),
    );
    final FileSystemEntityType type = await FileSystemEntity.type(
      file.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      return const _MediaMissing();
    }
    if (type != FileSystemEntityType.file) {
      return const _MediaRefused();
    }

    final String canonicalFile;
    try {
      canonicalFile = await file.resolveSymbolicLinks();
    } on FileSystemException {
      return const _MediaUnreadable();
    }
    if (!_samePath(
      canonicalFile,
      _join(canonicalObjects, '${layout.id}$kMediaFileSuffix'),
    )) {
      return const _MediaRefused();
    }

    final int length;
    try {
      length = await file.length();
    } on FileSystemException {
      return const _MediaUnreadable();
    }
    if (length <= 0 || length != media.length) {
      return const _MediaRefused();
    }
    return _MediaValid(file);
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // A leftover temporary file is incomplete, never committed media.
    }
  }

  String _join(String base, String name) =>
      '$base${Platform.pathSeparator}$name';

  String _basename(String path) {
    final int index = path.lastIndexOf(Platform.pathSeparator);
    return index < 0 ? path : path.substring(index + 1);
  }

  bool _samePath(String a, String b) =>
      Platform.isWindows ? a.toLowerCase() == b.toLowerCase() : a == b;
}

final class _MediaLayout {
  const _MediaLayout(this.id);

  final String id;
}

final class _Reservation {
  const _Reservation({required this.file, required this.relativePath});

  final File file;
  final String relativePath;
}

sealed class _MediaState {
  const _MediaState();
}

final class _MediaMissing extends _MediaState {
  const _MediaMissing();
}

final class _MediaRefused extends _MediaState {
  const _MediaRefused();
}

final class _MediaUnreadable extends _MediaState {
  const _MediaUnreadable();
}

final class _MediaValid extends _MediaState {
  const _MediaValid(this.file);

  final File file;
}
