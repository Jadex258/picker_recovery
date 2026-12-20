import 'dart:io';

import 'journal_codec.dart';
import 'journal_exceptions.dart';
import 'journal_records.dart';
import 'journal_store.dart';

/// Committed journal generation.
const String kJournalFileName = 'journal.json';

/// Last known valid generation, kept beside the primary.
const String kJournalBackupFileName = 'journal.json.bak';

/// Temporary file for the next primary generation.
const String kJournalTempFileName = 'journal.json.tmp';

/// Temporary file for the next backup generation.
const String kJournalBackupTempFileName = 'journal.json.bak.tmp';

/// Prefix of a preserved damaged primary.
const String kJournalCorruptPrefix = 'journal.corrupt.';

/// Suffix of a preserved damaged primary.
const String kJournalCorruptSuffix = '.json';

/// A boundary in the commit protocol, used for deterministic fault injection.
///
/// A fault thrown at a phase simulates process death at that point. The next
/// store instance must always find a complete generation.
enum JournalWritePhase {
  /// Before the temporary generation is written.
  beforeTempWrite,

  /// After the temporary generation is written and flushed.
  afterTempWrite,

  /// Before the current primary is copied to the backup.
  beforeBackupCopy,

  /// After the backup copy is written and flushed.
  afterBackupWrite,

  /// After the backup copy replaces the old backup.
  afterBackupReplace,

  /// Before the temporary generation replaces the primary.
  beforePrimaryReplace,

  /// After the temporary generation replaced the primary.
  afterPrimaryReplace,
}

/// Receives commit boundaries. Tests throw to simulate an interruption.
typedef JournalFaultInjector = void Function(JournalWritePhase phase);

/// File-backed [JournalStore].
///
/// Storage is confined to [directory] and the package-owned file names above.
/// No path is derived from a request id, a candidate id or a context key.
///
/// A write is committed when the flushed temporary file is renamed over the
/// primary. Before that rename the previous primary stays authoritative. The
/// backup always holds the last known valid generation. Dart and the operating
/// system expose no directory fsync, so this promises atomic replacement only
/// as far as the filesystem provides it; it does not promise power-loss
/// durability beyond that.
final class FileJournalStore implements JournalStore {
  /// Creates a store over one private root.
  ///
  /// [faultInjector] is for tests only. One store owns one root.
  FileJournalStore(this.directory, {this.faultInjector});

  /// The supplied private root.
  final Directory directory;

  final JournalFaultInjector? faultInjector;
  Future<void> _tail = Future<void>.value();
  JournalSnapshot? _snapshot;
  bool _closed = false;

  File get _primaryFile => File(_path(kJournalFileName));

  File get _backupFile => File(_path(kJournalBackupFileName));

  File get _tempFile => File(_path(kJournalTempFileName));

  File get _backupTempFile => File(_path(kJournalBackupTempFileName));

  String _path(String name) =>
      '${directory.path}${Platform.pathSeparator}$name';

  @override
  Future<JournalSnapshot> load() => _serialized(() async {
    _checkOpen();
    // A failed reload must not leave an earlier writable snapshot behind.
    _snapshot = null;
    final JournalSnapshot snapshot = await _readSnapshot();
    _snapshot = snapshot;
    return snapshot;
  });

  @override
  Future<JournalSnapshot> update(
    JournalState Function(JournalState current) change,
  ) => _serialized(() async {
    _checkOpen();
    final JournalSnapshot current = _snapshot ?? await _readSnapshot();
    if (!current.canWrite) {
      throw const JournalRecoveryRequiredException();
    }
    final JournalState next = change(current.state);
    final JournalDocument document = JournalDocument(
      state: next,
      generation: current.generation + 1,
    );
    final List<int> bytes = JournalCodec.encode(document);
    // Validate the exact bytes before any file is touched.
    JournalCodec.decode(bytes);
    try {
      // The cached snapshot is not authority over the disk. Revalidate the
      // exact generation before rotating the primary into the backup slot.
      final List<int>? backupSource = await _verifyForUpdate(current);
      await _commit(bytes, backupSource: backupSource);
    } catch (_) {
      // The disk no longer matches the cache, or the commit outcome is
      // uncertain. The next operation must reload before writing.
      _snapshot = null;
      rethrow;
    }
    final JournalSnapshot snapshot = JournalSnapshot(
      state: next,
      generation: document.generation,
      health: JournalHealth.healthy,
    );
    _snapshot = snapshot;
    return snapshot;
  });

  @override
  Future<JournalSnapshot> recoverFromBackup() => _serialized(() async {
    _checkOpen();
    final JournalSnapshot current = _snapshot ?? await _readSnapshot();
    if (current.health != JournalHealth.degraded) {
      _snapshot = current;
      return current;
    }

    final File backup = _backupFile;
    final JournalDocument backupDocument;
    try {
      backupDocument = JournalCodec.decode(await backup.readAsBytes());
    } on UnsupportedJournalVersionException {
      rethrow;
    } on JournalFormatException {
      throw const JournalCorruptedException('backup journal is damaged');
    } on FileSystemException {
      throw const JournalPersistenceException(
        'could not read the journal backup',
      );
    }
    if (backupDocument.generation != current.generation ||
        backupDocument.state != current.state) {
      throw const JournalCorruptedException('backup changed during recovery');
    }

    final File primary = _primaryFile;
    if (await _exists(primary.path)) {
      final List<int> primaryBytes;
      try {
        primaryBytes = await primary.readAsBytes();
      } on FileSystemException {
        throw const JournalPersistenceException(
          'could not read the damaged journal',
        );
      }
      try {
        JournalCodec.decode(primaryBytes);
        throw const JournalCorruptedException(
          'primary is valid; recovery is not required',
        );
      } on UnsupportedJournalVersionException {
        // Never quarantine or overwrite a newer format.
        rethrow;
      } on JournalFormatException {
        // Expected: the primary is damaged and will be preserved.
      }
      final File quarantine = await _nextCorruptFile();
      try {
        await primary.rename(quarantine.path);
      } on FileSystemException {
        throw const JournalPersistenceException(
          'could not preserve the damaged journal',
        );
      }
    }

    final JournalDocument document = JournalDocument(
      state: backupDocument.state,
      generation: backupDocument.generation + 1,
    );
    final List<int> bytes = JournalCodec.encode(document);
    JournalCodec.decode(bytes);
    try {
      // Recheck the exact backup that was presented, immediately before it
      // is used to commit a new generation.
      await _verifyForRecovery(backupDocument);
      await _commit(bytes, backupSource: null);
    } catch (_) {
      _snapshot = null;
      rethrow;
    }
    final JournalSnapshot snapshot = JournalSnapshot(
      state: document.state,
      generation: document.generation,
      health: JournalHealth.healthy,
    );
    _snapshot = snapshot;
    return snapshot;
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
      throw StateError('journal store is closed');
    }
  }

  void _fault(JournalWritePhase phase) => faultInjector?.call(phase);

  Future<JournalSnapshot> _readSnapshot() async {
    final FileSystemEntityType rootType = await FileSystemEntity.type(
      directory.path,
    );
    if (rootType == FileSystemEntityType.notFound) {
      return JournalSnapshot(
        state: JournalState.empty(),
        generation: 0,
        health: JournalHealth.fresh,
      );
    }
    if (rootType != FileSystemEntityType.directory) {
      throw const JournalPersistenceException(
        'journal root is not a directory',
      );
    }

    final File primary = _primaryFile;
    if (await _exists(primary.path)) {
      final _PrimaryRead result = await _readPrimary(primary);
      switch (result) {
        case _PrimaryReadOk(:final JournalDocument document):
          await _checkBackup(document);
          return JournalSnapshot(
            state: document.state,
            generation: document.generation,
            health: JournalHealth.healthy,
          );
        case _PrimaryReadFailed(:final JournalDegradedReason reason):
          final JournalDocument? backup = await _readBackupForFallback();
          if (backup == null) {
            throw const JournalCorruptedException(
              'primary journal is damaged and no valid backup exists',
            );
          }
          return JournalSnapshot(
            state: backup.state,
            generation: backup.generation,
            health: JournalHealth.degraded,
            degradedReason: reason,
          );
      }
    }

    final JournalDocument? backup = await _readBackupForFallback();
    if (backup != null) {
      return JournalSnapshot(
        state: backup.state,
        generation: backup.generation,
        health: JournalHealth.degraded,
        degradedReason: JournalDegradedReason.primaryMissing,
      );
    }
    return JournalSnapshot(
      state: JournalState.empty(),
      generation: 0,
      health: JournalHealth.fresh,
    );
  }

  Future<_PrimaryRead> _readPrimary(File primary) async {
    try {
      return _PrimaryReadOk(JournalCodec.decode(await primary.readAsBytes()));
    } on UnsupportedJournalVersionException {
      rethrow;
    } on JournalFormatException {
      return const _PrimaryReadFailed(JournalDegradedReason.primaryInvalid);
    } on FileSystemException {
      return const _PrimaryReadFailed(JournalDegradedReason.primaryUnreadable);
    }
  }

  Future<void> _checkBackup(JournalDocument primary) async {
    final File backup = _backupFile;
    if (!await _exists(backup.path)) {
      return;
    }
    try {
      final JournalDocument document = JournalCodec.decode(
        await backup.readAsBytes(),
      );
      if (document.generation > primary.generation) {
        throw const JournalCorruptedException(
          'backup generation is newer than the primary',
        );
      }
      if (document.generation == primary.generation &&
          document.state != primary.state) {
        throw const JournalCorruptedException(
          'backup contradicts the primary at the same generation',
        );
      }
    } on UnsupportedJournalVersionException {
      rethrow;
    } on JournalFormatException {
      // A damaged backup is ignored while the primary is valid.
    } on FileSystemException {
      // An unreadable backup is ignored while the primary is valid.
    }
  }

  Future<JournalDocument?> _readBackupForFallback() async {
    final File backup = _backupFile;
    if (!await _exists(backup.path)) {
      return null;
    }
    try {
      return JournalCodec.decode(await backup.readAsBytes());
    } on UnsupportedJournalVersionException {
      rethrow;
    } on JournalFormatException {
      throw const JournalCorruptedException('backup journal is damaged');
    } on FileSystemException {
      throw const JournalCorruptedException('backup journal is unreadable');
    }
  }

  Future<List<int>?> _verifyForUpdate(JournalSnapshot current) async {
    final File primary = _primaryFile;
    final File backup = _backupFile;
    final bool primaryExists = await _exists(primary.path);

    if (current.generation == 0) {
      if (primaryExists) {
        throw const JournalCorruptedException(
          'a primary appeared after the journal was loaded',
        );
      }
      if (await _exists(backup.path)) {
        // Decode first so a future format keeps its typed error.
        await _readDocument(backup);
        throw const JournalCorruptedException(
          'a backup appeared after the journal was loaded',
        );
      }
      return null;
    }

    if (!primaryExists) {
      throw const JournalCorruptedException(
        'the primary journal disappeared after it was loaded',
      );
    }
    final _ReadDocument primaryRead = await _readDocument(primary);
    if (primaryRead.document.generation != current.generation ||
        primaryRead.document.state != current.state) {
      throw const JournalCorruptedException(
        'the primary journal changed after it was loaded',
      );
    }

    if (await _exists(backup.path)) {
      final _ReadDocument backupRead;
      try {
        backupRead = await _readDocument(backup);
      } on JournalCorruptedException {
        // A damaged backup is replaceable. A future one rethrows before this.
        return primaryRead.bytes;
      }
      if (backupRead.document.generation > primaryRead.document.generation) {
        throw const JournalCorruptedException(
          'backup generation is newer than the primary',
        );
      }
      if (backupRead.document.generation == primaryRead.document.generation &&
          backupRead.document.state != primaryRead.document.state) {
        throw const JournalCorruptedException(
          'backup contradicts the primary at the same generation',
        );
      }
    }
    return primaryRead.bytes;
  }

  Future<void> _verifyForRecovery(JournalDocument expected) async {
    final File primary = _primaryFile;
    if (await _exists(primary.path)) {
      throw const JournalCorruptedException(
        'a primary appeared during recovery',
      );
    }
    final File backup = _backupFile;
    if (!await _exists(backup.path)) {
      throw const JournalCorruptedException(
        'the backup disappeared during recovery',
      );
    }
    final _ReadDocument backupRead = await _readDocument(backup);
    if (backupRead.document != expected) {
      throw const JournalCorruptedException('backup changed during recovery');
    }
  }

  Future<_ReadDocument> _readDocument(File file) async {
    final List<int> bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException {
      throw const JournalPersistenceException('could not read the journal');
    }
    try {
      return _ReadDocument(JournalCodec.decode(bytes), bytes);
    } on UnsupportedJournalVersionException {
      rethrow;
    } on JournalFormatException {
      throw const JournalCorruptedException(
        'journal file is not a valid generation',
      );
    }
  }

  Future<void> _commit(
    List<int> bytes, {
    required List<int>? backupSource,
  }) async {
    try {
      await directory.create(recursive: true);
    } on FileSystemException {
      throw const JournalPersistenceException(
        'could not create the journal directory',
      );
    }

    final File primary = _primaryFile;
    final File backup = _backupFile;
    final File temp = _tempFile;
    final File backupTemp = _backupTempFile;

    if (backupSource == null && await _exists(primary.path)) {
      throw const JournalCorruptedException(
        'a primary appeared before the journal could be committed',
      );
    }

    _fault(JournalWritePhase.beforeTempWrite);
    try {
      await temp.writeAsBytes(bytes, flush: true);
    } on FileSystemException {
      throw const JournalPersistenceException('could not write the journal');
    }
    _fault(JournalWritePhase.afterTempWrite);

    if (backupSource != null) {
      _fault(JournalWritePhase.beforeBackupCopy);
      try {
        await backupTemp.writeAsBytes(backupSource, flush: true);
      } on FileSystemException {
        throw const JournalPersistenceException(
          'could not write the journal backup',
        );
      }
      _fault(JournalWritePhase.afterBackupWrite);
      try {
        await backupTemp.rename(backup.path);
      } on FileSystemException {
        throw const JournalPersistenceException(
          'could not replace the journal backup',
        );
      }
      _fault(JournalWritePhase.afterBackupReplace);
    }

    _fault(JournalWritePhase.beforePrimaryReplace);
    try {
      await temp.rename(primary.path);
    } on FileSystemException {
      throw const JournalPersistenceException(
        'could not commit the journal generation',
      );
    }
    _fault(JournalWritePhase.afterPrimaryReplace);
  }

  Future<bool> _exists(String path) async =>
      await FileSystemEntity.type(path) != FileSystemEntityType.notFound;

  Future<File> _nextCorruptFile() async {
    for (int index = 1; ; index++) {
      final File file = File(
        _path('$kJournalCorruptPrefix$index$kJournalCorruptSuffix'),
      );
      if (!await _exists(file.path)) {
        return file;
      }
    }
  }
}

final class _ReadDocument {
  const _ReadDocument(this.document, this.bytes);

  final JournalDocument document;
  final List<int> bytes;
}

sealed class _PrimaryRead {
  const _PrimaryRead();
}

final class _PrimaryReadOk extends _PrimaryRead {
  const _PrimaryReadOk(this.document);
  final JournalDocument document;
}

final class _PrimaryReadFailed extends _PrimaryRead {
  const _PrimaryReadFailed(this.reason);
  final JournalDegradedReason reason;
}
