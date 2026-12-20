import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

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

/// Name of the durable owner identity file at the media root.
const String kMediaOwnerFileName = 'owner.id';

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

  /// Before a verified file is opened for reading.
  beforeRead,

  /// After a bounded read probe succeeded.
  afterRead,
}

/// Receives media protocol boundaries. Tests throw to simulate an interruption.
typedef MediaFaultInjector = void Function(MediaPhase phase);

/// Test-only exclusive creation of one file.
///
/// The default is [File.create] with `exclusive: true`.
typedef MediaExclusiveFileCreator = Future<void> Function(File file);

/// Test-only enumeration of one directory.
///
/// The default is [Directory.list] without following links.
typedef MediaDirectoryLister = Stream<FileSystemEntity> Function(
  Directory directory,
);

/// Test-only writer for one temporary media file.
abstract interface class MediaTempWriter {
  /// Appends [bytes].
  Future<void> write(List<int> bytes);

  /// Flushes buffered bytes.
  Future<void> flush();

  /// Finalizes the file.
  Future<void> close();
}

/// Test-only factory for a [MediaTempWriter].
typedef MediaTempWriterFactory = Future<MediaTempWriter> Function(File file);

/// File-backed [MediaStore].
///
/// Layout under the supplied root:
///
/// | Name | Purpose |
/// | --- | --- |
/// | `objects/<32 hex>.media` | Committed media |
/// | `incoming/<32 hex>.part` | Temporary copy |
/// | `owner.id` | Durable identity of this root, 32 lowercase hex |
///
/// A committed file is written as a zero-length reservation, then replaced by
/// the flushed temporary file. The reservation therefore makes the final name
/// exclusive without ever truncating an existing file. A zero-length
/// package-named file is an incomplete reservation, never valid media: an
/// empty source is rejected.
///
/// The owner identity binds read references to this root. It is an identity,
/// not a secret or an authentication proof: two roots can hold the same
/// relative path and length, and a reference issued by one is refused by the
/// other. Preserve `owner.id` with the root and never copy it to another root;
/// replacing it re-identifies the root and invalidates earlier references.
/// A caller that persists a reference persists caller data, which the package
/// cannot authenticate.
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
  /// [faultInjector], [chunkSize], [objectIdGenerator],
  /// [exclusiveFileCreator], [directoryLister] and [tempWriterFactory] are for
  /// tests only. The root must be a real directory or a path that can become
  /// one; it must not be a symbolic link.
  FileMediaStore(
    this.directory, {
    this.faultInjector,
    this.chunkSize = kMediaCopyChunkSize,
    this.objectIdGenerator,
    this.exclusiveFileCreator,
    this.directoryLister,
    this.tempWriterFactory,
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

  /// Optional test-only exclusive file creator.
  final MediaExclusiveFileCreator? exclusiveFileCreator;

  /// Optional test-only directory lister.
  final MediaDirectoryLister? directoryLister;

  /// Optional test-only temporary writer factory.
  final MediaTempWriterFactory? tempWriterFactory;

  final Random _random = Random.secure();
  Future<void> _tail = Future<void>.value();
  String? _ownerId;
  bool _closed = false;

  static final RegExp _objectIdPattern = RegExp(r'^[0-9a-f]{32}$');

  // POSIX EEXIST.
  static const int _posixExistsCode = 17;

  // Windows ERROR_FILE_EXISTS and ERROR_ALREADY_EXISTS.
  static const int _windowsFileExistsCode = 80;
  static const int _windowsAlreadyExistsCode = 183;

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
            ownerId: await _ensureOwnerId(),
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
  Future<bool> canRead(StoredMedia media) => _serialized(() async {
    _checkOpen();
    final _MediaLayout? layout = _layoutOf(media);
    if (layout == null) {
      throw const MediaReferenceException();
    }
    if (media.ownerId != await _ensureOwnerId()) {
      throw const MediaReferenceException();
    }
    final _MediaState state = await _inspect(media, layout);
    switch (state) {
      case _MediaMissing():
        return false;
      case _MediaRefused():
      case _MediaUnreadable():
        throw const MediaReferenceException();
      case _MediaValid(:final File file):
        return _probeReadable(file);
    }
  });

  @override
  Future<Uint8List> read(StoredMedia media) => _serialized(() async {
    _checkOpen();
    final _MediaLayout? layout = _layoutOf(media);
    if (layout == null) {
      throw const MediaReferenceException();
    }
    if (media.ownerId != await _ensureOwnerId()) {
      throw const MediaReferenceException();
    }
    final _MediaState state = await _inspect(media, layout);
    switch (state) {
      case _MediaMissing():
      case _MediaRefused():
      case _MediaUnreadable():
        throw const MediaReferenceException();
      case _MediaValid(:final File file):
        _fault(MediaPhase.beforeRead);
        final Uint8List bytes;
        try {
          bytes = await file.readAsBytes();
        } on FileSystemException {
          throw const MediaReferenceException();
        }
        _fault(MediaPhase.afterRead);
        // The length was checked before reading; a concurrent writer outside
        // the single-owner rule could still change the file in between.
        if (bytes.length != media.length) {
          throw const MediaReferenceException();
        }
        return bytes;
    }
  });

  @override
  Future<String> ownershipId() => _serialized(() async {
    _checkOpen();
    return _ensureOwnerId();
  });

  /// Reads one byte to prove read access without allocating the whole file.
  Future<bool> _probeReadable(File file) async {
    RandomAccessFile? handle;
    try {
      _fault(MediaPhase.beforeRead);
      handle = await file.open(mode: FileMode.read);
      final List<int> probe = await handle.read(1);
      _fault(MediaPhase.afterRead);
      return probe.isNotEmpty;
    } on FileSystemException {
      return false;
    } finally {
      try {
        await handle?.close();
      } on FileSystemException {
        // A failed close does not turn a proven read into a failure.
      }
    }
  }

  /// Creates or validates only the root directory for the owner identity.
  ///
  /// It deliberately does not touch the owned subdirectories: a damaged
  /// `objects` entry must still be reported by the media operation itself.
  Future<void> _ensureOwnerRoot() async {
    final FileSystemEntityType type = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      try {
        await directory.create(recursive: true);
      } on FileSystemException {
        throw const MediaPersistenceException();
      }
    } else if (type != FileSystemEntityType.directory) {
      throw const MediaRootException();
    }
  }

  /// Loads or creates the durable identity of this root.
  Future<String> _ensureOwnerId() async {
    final String? cached = _ownerId;
    if (cached != null) {
      return cached;
    }
    await _ensureOwnerRoot();
    final File file = File(_join(directory.path, kMediaOwnerFileName));
    final FileSystemEntityType type = await FileSystemEntity.type(
      file.path,
      followLinks: false,
    );
    String? id;
    if (type == FileSystemEntityType.notFound) {
      id = _randomId();
      try {
        await file.writeAsString(id, flush: true);
      } on FileSystemException {
        throw const MediaPersistenceException();
      }
    } else if (type == FileSystemEntityType.file) {
      try {
        id = (await file.readAsString()).trim();
      } on FileSystemException {
        throw const MediaRootException();
      }
    } else {
      throw const MediaRootException();
    }
    if (!_objectIdPattern.hasMatch(id)) {
      throw const MediaRootException();
    }
    _ownerId = id;
    return id;
  }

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
      await for (final FileSystemEntity entity in _listEntries(objects)) {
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
      await for (final FileSystemEntity _ in _listEntries(incoming)) {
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
        await _createExclusive(file);
        return file;
      } on FileSystemException catch (error) {
        if (await _isNameCollision(error, file)) {
          continue;
        }
        throw const MediaPersistenceException();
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
        await _createExclusive(file);
        return _Reservation(
          file: file,
          relativePath: '$kMediaObjectsDirectoryName/$name',
        );
      } on FileSystemException catch (error) {
        if (await _isNameCollision(error, file)) {
          continue;
        }
        throw const MediaPersistenceException();
      }
    }
    throw const MediaDestinationExistsException();
  }

  Future<bool> _isNameCollision(FileSystemException error, File file) async {
    // The VM maps a real existing-file failure to this typed subtype on every
    // platform. Prefer it over interpreting a numeric code.
    if (error is PathExistsException) {
      return true;
    }
    final int? code = error.osError?.errorCode;
    if (code != null) {
      // The same number means different things per platform: 17 is EEXIST on
      // POSIX but an unrelated Windows error, while 80 and 183 are Windows
      // codes only.
      if (Platform.isWindows) {
        return code == _windowsFileExistsCode ||
            code == _windowsAlreadyExistsCode;
      }
      return code == _posixExistsCode;
    }
    try {
      return await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.notFound;
    } on FileSystemException {
      return false;
    }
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
    MediaTempWriter? output;
    try {
      output = await _openTemp(temp);
      int copied = 0;
      Object? failure;
      StackTrace? failureStack;
      try {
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
            await output.write(chunk);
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
      } catch (error, stackTrace) {
        failure = error;
        failureStack = stackTrace;
      }

      // Finalization is part of the copy. A matching length cannot turn a
      // failed writer close into success, and it must not hide an earlier
      // failure either.
      try {
        await output.close();
      } catch (error, stackTrace) {
        if (failure == null) {
          failure = error is FileSystemException
              ? const MediaCloseException()
              : error;
          failureStack = stackTrace;
        }
      }
      if (failure != null) {
        Error.throwWithStackTrace(failure, failureStack!);
      }
      return copied;
    } finally {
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

  Future<MediaTempWriter> _openTemp(File temp) async {
    final MediaTempWriterFactory? factory = tempWriterFactory;
    if (factory != null) {
      return factory(temp);
    }
    try {
      return _RandomAccessFileWriter(await temp.open(mode: FileMode.writeOnly));
    } on FileSystemException {
      throw const MediaCopyException();
    }
  }

  Future<void> _createExclusive(File file) =>
      exclusiveFileCreator?.call(file) ?? file.create(exclusive: true);

  Stream<FileSystemEntity> _listDirectory(Directory directory) =>
      directoryLister?.call(directory) ?? directory.list(followLinks: false);

  Stream<FileSystemEntity> _listEntries(Directory directory) async* {
    try {
      await for (final FileSystemEntity entity in _listDirectory(directory)) {
        yield entity;
      }
    } on FileSystemException {
      throw const MediaInventoryException();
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

final class _RandomAccessFileWriter implements MediaTempWriter {
  _RandomAccessFileWriter(this._file);

  final RandomAccessFile _file;

  @override
  Future<void> write(List<int> bytes) async {
    await _file.writeFrom(bytes);
  }

  @override
  Future<void> flush() async {
    await _file.flush();
  }

  @override
  Future<void> close() => _file.close();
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
