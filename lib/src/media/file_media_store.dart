import 'dart:convert';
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

/// Suffix of a committed legacy media file.
const String kMediaFileSuffix = '.media';

/// Suffix of a committed new-format media file.
const String kMediaV1FileSuffix = '.p1.media';

/// Suffix of the deletion-permit record for a new-format media file.
const String kMediaPermitSuffix = '.p1.right';

/// Suffix of a temporary permit replacement.
const String kMediaPermitTempSuffix = '.p1.right.tmp';

/// Canonical permit format version.
const int kMediaPermitFormat = 1;

/// Canonical permit state allowing one verified deletion.
const String kMediaPermitDeletable = 'deletable';

/// Canonical permit state that permanently forbids deletion.
const String kMediaPermitProtected = 'protected';

/// Suffix of a temporary media copy.
const String kMediaTempFileSuffix = '.part';

/// Name of the durable owner identity file at the media root.
const String kMediaOwnerFileName = 'owner.id';

/// Maximum bytes accepted for a canonical permit record.
///
/// A valid permit is much smaller; this bounds reads before decoding.
const int kMaxPermitBytes = 512;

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
    this.protectTempNameForTest,
    this.beforePermitReadForTest,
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

  /// Optional test-only temp name for protect permit replacement.
  final String Function(String permitFileName)? protectTempNameForTest;

  /// Optional test-only hook before reading a permit file.
  final void Function(String permitFileName)? beforePermitReadForTest;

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
        final String ownerId = await _readOwnerId();
        File? temp;
        File? reservation;
        File? permitFile;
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
          final _Reservation reserved = await _reserveDestination(
            ownerId: ownerId,
            length: copied,
          );
          reservation = reserved.file;
          permitFile = reserved.permitFile;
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
            ownerId: ownerId,
          );
        } finally {
          if (!committed) {
            if (temp != null) {
              await _deleteQuietly(temp);
            }
            if (reservation != null) {
              await _deleteQuietly(reservation);
            }
            // Permit was published only for this failed unpublished copy.
            if (permitFile != null) {
              await _deleteQuietly(permitFile);
            }
          }
        }
      });

  @override
  Future<void> protect(StoredMedia media) => _serialized(() async {
    _checkOpen();
    final _MediaLayout? layout = _layoutOf(media);
    if (layout == null) {
      throw const MediaReferenceException();
    }
    if (layout.isLegacy) {
      // Legacy media has no permit and is never deletable by new code.
      return;
    }
    final String ownerId = await _readOwnerId();
    if (media.ownerId == null || media.ownerId != ownerId) {
      throw const MediaReferenceException();
    }
    // Validate the media itself is a real, confined, owned object.
    final _MediaState state = await _inspect(media, layout);
    switch (state) {
      case _MediaMissing():
      case _MediaRefused():
        throw const MediaReferenceException();
      case _MediaUnreadable():
        throw const MediaPersistenceException();
      case _MediaValid():
        break;
    }

    final _PermitRecord current = await _readPermit(
      layout: layout,
      ownerId: ownerId,
      length: media.length,
    );
    if (current.isProtected) {
      return; // idempotent
    }
    if (!current.isDeletable) {
      throw const MediaReferenceException();
    }

    final _PermitRecord protected = _PermitRecord(
      format: kMediaPermitFormat,
      state: kMediaPermitProtected,
      ownerId: ownerId,
      relativePath: layout.relativePath,
      length: media.length,
    );
    final List<int> bytes = _encodePermit(protected);
    final Directory objects = Directory(
      _join(directory.path, kMediaObjectsDirectoryName),
    );
    final File permit = File(_join(objects.path, layout.permitFileName));
    final String tempName =
        protectTempNameForTest?.call(layout.permitFileName) ??
        '${layout.permitFileName}.tmp.${_randomId()}';
    final File temp = File(_join(objects.path, tempName));
    var tempOwned = false;
    try {
      await _createExclusive(temp);
      tempOwned = true;
      await _writePermitFileExclusive(temp, bytes);
      await _verifyPermitBytes(temp, bytes);
      await temp.rename(permit.path);
      tempOwned = false;
    } on FileSystemException {
      if (tempOwned) {
        await _deleteQuietly(temp);
      }
      throw const MediaPersistenceException();
    } catch (_) {
      if (tempOwned) {
        await _deleteQuietly(temp);
      }
      rethrow;
    }
    // Re-read and verify final protection before returning.
    final _PermitRecord verified = await _readPermit(
      layout: layout,
      ownerId: ownerId,
      length: media.length,
    );
    if (!verified.isProtected) {
      throw const MediaPersistenceException();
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
        // Legacy names are permanently protected. New names require a valid
        // deletable permit for this exact root/path/length and owner.
        if (layout.isLegacy) {
          return const MediaCleanupResult(MediaCleanupOutcome.refused);
        }
        final String ownerId;
        try {
          ownerId = await _readOwnerId();
        } on MediaReferenceException {
          return const MediaCleanupResult(MediaCleanupOutcome.refused);
        } on MediaPersistenceException {
          return const MediaCleanupResult(MediaCleanupOutcome.failed);
        } on MediaException {
          return const MediaCleanupResult(MediaCleanupOutcome.refused);
        }
        // Missing or mismatched owner identity cannot authorize deletion.
        if (media.ownerId == null || media.ownerId != ownerId) {
          return const MediaCleanupResult(MediaCleanupOutcome.refused);
        }
        final _PermitRecord permit;
        try {
          permit = await _readPermit(
            layout: layout,
            ownerId: ownerId,
            length: media.length,
          );
        } on MediaReferenceException {
          return const MediaCleanupResult(MediaCleanupOutcome.refused);
        } on MediaPersistenceException {
          return const MediaCleanupResult(MediaCleanupOutcome.failed);
        } on MediaException {
          return const MediaCleanupResult(MediaCleanupOutcome.failed);
        }
        if (!permit.isDeletable) {
          return const MediaCleanupResult(MediaCleanupOutcome.refused);
        }
        try {
          await file.delete();
        } on FileSystemException {
          return const MediaCleanupResult(MediaCleanupOutcome.failed);
        }
        // Best effort: remove only the matching permit. A stranded record is
        // never reusable and never counts as another image deletion.
        try {
          final File permitFile = File(
            _join(
              directory.path,
              _join(kMediaObjectsDirectoryName, layout.permitFileName),
            ),
          );
          final List<int> bytes = await _readBoundedBytes(
            permitFile,
            kMaxPermitBytes,
          );
          final _PermitRecord current = _parsePermit(
            bytes,
            layout: layout,
            ownerId: ownerId,
            length: media.length,
          );
          if (current.isDeletable) {
            await permitFile.delete();
          }
        } catch (_) {
          // Ignore: media is already gone; sidecar cleanup is not deletion.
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
    if (media.ownerId != await _readOwnerId()) {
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
    if (media.ownerId != await _readOwnerId()) {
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

  Future<_Reservation> _reserveDestination({
    required String ownerId,
    required int length,
  }) async {
    final Directory objects = Directory(
      _join(directory.path, kMediaObjectsDirectoryName),
    );
    for (int attempt = 0; attempt < 8; attempt++) {
      final String id = _nextObjectId();
      final _MediaLayout layout = _MediaLayout(id, isLegacy: false);
      final File file = File(_join(objects.path, layout.fileName));
      final File permit = File(_join(objects.path, layout.permitFileName));
      // Never reuse a surviving record or collide with a stranded sidecar.
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.notFound ||
          await FileSystemEntity.type(permit.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
        continue;
      }
      File? createdFile;
      File? createdPermit;
      try {
        await _createExclusive(file);
        createdFile = file;
        await _createExclusive(permit);
        createdPermit = permit;

        final _PermitRecord record = _PermitRecord(
          format: kMediaPermitFormat,
          state: kMediaPermitDeletable,
          ownerId: ownerId,
          relativePath: layout.relativePath,
          length: length,
        );
        final List<int> bytes = _encodePermit(record);
        await _writePermitFileExclusive(permit, bytes);
        await _verifyPermitBytes(permit, bytes);
        // Re-read and validate before publishing media.
        final _PermitRecord verified = await _readPermit(
          layout: layout,
          ownerId: ownerId,
          length: length,
        );
        if (!verified.isDeletable) {
          throw const MediaPersistenceException();
        }

        return _Reservation(
          file: file,
          relativePath: layout.relativePath,
          layout: layout,
          permitFile: permit,
        );
      } on FileSystemException catch (error) {
        if (createdPermit != null) {
          await _deleteQuietly(createdPermit);
        }
        if (createdFile != null) {
          await _deleteQuietly(createdFile);
        }
        if (await _isNameCollision(error, file) ||
            await _isNameCollision(error, permit)) {
          continue;
        }
        throw const MediaPersistenceException();
      } on MediaException {
        if (createdPermit != null) {
          await _deleteQuietly(createdPermit);
        }
        if (createdFile != null) {
          await _deleteQuietly(createdFile);
        }
        rethrow;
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

  Future<String> _readOwnerId() async {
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

  List<int> _encodePermit(_PermitRecord record) {
    // Canonical JSON with fixed key order and no optional fields.
    final String json =
        '{"format":${record.format},"length":${record.length},"ownerId":"${record.ownerId}","relativePath":"${record.relativePath}","state":"${record.state}"}';
    return utf8.encode(json);
  }

  _PermitRecord _parsePermit(
    List<int> bytes, {
    required _MediaLayout layout,
    required String ownerId,
    required int length,
  }) {
    final Object? raw;
    try {
      raw = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const MediaReferenceException();
    }
    if (raw is! Map<String, Object?>) {
      throw const MediaReferenceException();
    }
    const keys = {'format', 'length', 'ownerId', 'relativePath', 'state'};
    if (raw.length != keys.length || !raw.keys.every(keys.contains)) {
      throw const MediaReferenceException();
    }
    final format = raw['format'];
    final recLength = raw['length'];
    final recOwner = raw['ownerId'];
    final recPath = raw['relativePath'];
    final recState = raw['state'];
    if (format is! int ||
        recLength is! int ||
        recOwner is! String ||
        recPath is! String ||
        recState is! String) {
      throw const MediaReferenceException();
    }
    if (format != kMediaPermitFormat) {
      throw const MediaReferenceException();
    }
    if (recState != kMediaPermitDeletable &&
        recState != kMediaPermitProtected) {
      throw const MediaReferenceException();
    }
    if (!_objectIdPattern.hasMatch(recOwner)) {
      throw const MediaReferenceException();
    }
    if (recLength != length || recLength <= 0) {
      throw const MediaReferenceException();
    }
    if (recOwner != ownerId) {
      throw const MediaReferenceException();
    }
    if (recPath != layout.relativePath) {
      throw const MediaReferenceException();
    }
    final record = _PermitRecord(
      format: format,
      state: recState,
      ownerId: recOwner,
      relativePath: recPath,
      length: recLength,
    );
    final canonical = _encodePermit(record);
    if (bytes.length != canonical.length) {
      throw const MediaReferenceException();
    }
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] != canonical[i]) {
        throw const MediaReferenceException();
      }
    }
    return record;
  }

  Future<_PermitRecord> _readPermit({
    required _MediaLayout layout,
    required String ownerId,
    required int length,
  }) async {
    if (layout.isLegacy) {
      throw const MediaReferenceException();
    }
    final File file = File(
      _join(
        directory.path,
        _join(kMediaObjectsDirectoryName, layout.permitFileName),
      ),
    );
    final FileSystemEntityType type;
    try {
      type = await FileSystemEntity.type(file.path, followLinks: false);
    } on FileSystemException {
      throw const MediaPersistenceException();
    }
    if (type != FileSystemEntityType.file) {
      throw const MediaReferenceException();
    }
    final String canonicalObjects;
    final String canonicalFile;
    try {
      final String canonicalRoot = await directory.resolveSymbolicLinks();
      canonicalObjects = await Directory(
        _join(directory.path, kMediaObjectsDirectoryName),
      ).resolveSymbolicLinks();
      if (!_samePath(
        canonicalObjects,
        _join(canonicalRoot, kMediaObjectsDirectoryName),
      )) {
        throw const MediaReferenceException();
      }
      canonicalFile = await file.resolveSymbolicLinks();
    } on MediaReferenceException {
      rethrow;
    } on FileSystemException {
      throw const MediaPersistenceException();
    }
    if (!_samePath(
      canonicalFile,
      _join(canonicalObjects, layout.permitFileName),
    )) {
      throw const MediaReferenceException();
    }
    final List<int> bytes;
    try {
      beforePermitReadForTest?.call(layout.permitFileName);
      bytes = await _readBoundedBytes(file, kMaxPermitBytes);
    } on MediaReferenceException {
      rethrow;
    } on FileSystemException {
      throw const MediaPersistenceException();
    }
    return _parsePermit(
      bytes,
      layout: layout,
      ownerId: ownerId,
      length: length,
    );
  }

  Future<void> _writePermitFileExclusive(File file, List<int> bytes) async {
    final RandomAccessFile handle = await file.open(mode: FileMode.writeOnly);
    try {
      await handle.writeFrom(bytes);
      await handle.flush();
    } finally {
      await handle.close();
    }
  }

  Future<void> _verifyPermitBytes(File file, List<int> expected) async {
    final List<int> actual;
    try {
      actual = await _readBoundedBytes(file, kMaxPermitBytes);
    } on MediaReferenceException {
      throw const MediaPersistenceException();
    } on FileSystemException {
      throw const MediaPersistenceException();
    }
    if (actual.length != expected.length) {
      throw const MediaPersistenceException();
    }
    for (var i = 0; i < actual.length; i++) {
      if (actual[i] != expected[i]) {
        throw const MediaPersistenceException();
      }
    }
  }

  _MediaLayout? _layoutOf(StoredMedia media) {
    final List<String> segments = media.relativePath.split('/');
    if (segments.length != 2 || segments.first != kMediaObjectsDirectoryName) {
      return null;
    }
    return _layoutOfFileName(segments.last);
  }

  _MediaLayout? _layoutOfFileName(String name) {
    if (name.endsWith(kMediaV1FileSuffix)) {
      final String id = name.substring(
        0,
        name.length - kMediaV1FileSuffix.length,
      );
      if (!_objectIdPattern.hasMatch(id)) {
        return null;
      }
      return _MediaLayout(id, isLegacy: false);
    }
    if (name.endsWith(kMediaFileSuffix)) {
      final String id = name.substring(
        0,
        name.length - kMediaFileSuffix.length,
      );
      // Legacy only: a new-format name would have matched .p1.media above.
      if (!_objectIdPattern.hasMatch(id)) {
        return null;
      }
      return _MediaLayout(id, isLegacy: true);
    }
    return null;
  }

  bool _isObjectFileName(String name) => _layoutOfFileName(name) != null;

  Future<_MediaState> _inspect(StoredMedia media, _MediaLayout layout) async {
    final FileSystemEntityType rootType;
    try {
      rootType = await FileSystemEntity.type(
        directory.path,
        followLinks: false,
      );
    } on FileSystemException {
      throw const MediaRootException();
    }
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
    final FileSystemEntityType objectsType;
    try {
      objectsType = await FileSystemEntity.type(
        objects.path,
        followLinks: false,
      );
    } on FileSystemException {
      return const _MediaUnreadable();
    }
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

    final File file = File(_join(objects.path, layout.fileName));
    final FileSystemEntityType type;
    try {
      type = await FileSystemEntity.type(file.path, followLinks: false);
    } on FileSystemException {
      return const _MediaUnreadable();
    }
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
    if (!_samePath(canonicalFile, _join(canonicalObjects, layout.fileName))) {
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

  Future<List<int>> _readBoundedBytes(File file, int maxBytes) async {
    final RandomAccessFile handle = await file.open(mode: FileMode.read);
    try {
      final int length = await handle.length();
      if (length < 0 || length > maxBytes) {
        throw const MediaReferenceException();
      }
      final Uint8List bytes = await handle.read(length);
      if (bytes.length != length) {
        throw const MediaReferenceException();
      }
      final int extra = await handle.readByte();
      if (extra != -1) {
        throw const MediaReferenceException();
      }
      return bytes;
    } finally {
      await handle.close();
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
  const _MediaLayout(this.id, {required this.isLegacy});

  final String id;
  final bool isLegacy;

  String get fileName =>
      '$id${isLegacy ? kMediaFileSuffix : kMediaV1FileSuffix}';
  String get relativePath => '$kMediaObjectsDirectoryName/$fileName';
  String get permitFileName => '$id$kMediaPermitSuffix';
}

final class _Reservation {
  const _Reservation({
    required this.file,
    required this.relativePath,
    required this.layout,
    this.permitFile,
  });

  final File file;
  final String relativePath;
  final _MediaLayout layout;
  final File? permitFile;
}

final class _PermitRecord {
  const _PermitRecord({
    required this.format,
    required this.state,
    required this.ownerId,
    required this.relativePath,
    required this.length,
  });

  final int format;
  final String state;
  final String ownerId;
  final String relativePath;
  final int length;

  bool get isDeletable => state == kMediaPermitDeletable;
  bool get isProtected => state == kMediaPermitProtected;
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
