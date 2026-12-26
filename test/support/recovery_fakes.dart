import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:picker_recovery/src/coordinator/picker_adapter.dart';
import 'package:picker_recovery/src/coordinator/recovery_coordinator.dart';
import 'package:picker_recovery/src/journal/file_journal_store.dart';
import 'package:picker_recovery/src/journal/journal_codec.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';
import 'package:picker_recovery/src/journal/journal_store.dart';
import 'package:picker_recovery/src/media.dart';
import 'package:picker_recovery/src/media/file_media_store.dart';
import 'package:picker_recovery/src/media/media_store.dart';
import 'package:picker_recovery/src/pick_source.dart';

String joinPath(String base, String name) =>
    '$base${Platform.pathSeparator}$name';

String? _currentAccount() {
  if (!Platform.isWindows) {
    return null;
  }
  final String? domain = Platform.environment['USERDOMAIN'];
  final String? user = Platform.environment['USERNAME'];
  if (user == null || user.isEmpty) {
    return null;
  }
  return domain == null || domain.isEmpty ? user : '$domain\\$user';
}

/// Removes read permission from [file] for the current user.
///
/// Returns true only when a read attempt now fails. The caller must restore
/// the permission with [restoreRead]. Returns false when the host cannot deny
/// the read, for example when the test runs as root.
Future<bool> denyRead(File file) async {
  final ProcessResult result;
  if (Platform.isWindows) {
    final String? account = _currentAccount();
    if (account == null) {
      return false;
    }
    result = await Process.run('icacls', <String>[
      file.path,
      '/deny',
      '$account:(RD)',
    ]);
  } else {
    result = await Process.run('chmod', <String>['000', file.path]);
  }
  if (result.exitCode != 0) {
    return false;
  }
  try {
    await file.readAsBytes();
    await restoreRead(file);
    return false;
  } on FileSystemException {
    return true;
  }
}

/// Restores ordinary read permission for [file].
Future<void> restoreRead(File file) async {
  if (Platform.isWindows) {
    final String? account = _currentAccount();
    if (account != null) {
      await Process.run('icacls', <String>[file.path, '/remove:d', account]);
    }
  } else {
    await Process.run('chmod', <String>['644', file.path]);
  }
}

/// Mutable clock for deterministic time assertions.
final class TestClock {
  TestClock(this.now);

  DateTime now;

  DateTime call() => now;

  void advance(Duration duration) => now = now.add(duration);
}

/// Deterministic identifier sequence.
final class SequentialIds {
  SequentialIds([this.prefix = 'id']);

  final String prefix;
  int _next = 0;

  String call() => '${prefix}_${_next++}';
}

/// Throws at [phase] during update number [updateIndex] (zero-based).
JournalFaultInjector throwOnUpdate(
  int updateIndex, {
  JournalWritePhase phase = JournalWritePhase.beforeTempWrite,
  Object? error,
}) {
  int updates = 0;
  return (JournalWritePhase current) {
    if (current != phase) {
      return;
    }
    if (updates == updateIndex) {
      throw error ?? const FileSystemException('injected journal failure');
    }
    updates++;
  };
}

/// Throws at one media protocol boundary.
MediaFaultInjector throwOnMediaPhase(MediaPhase phase, {Object? error}) =>
    (MediaPhase current) {
      if (current == phase) {
        throw error ?? const FileSystemException('injected media failure');
      }
    };

/// Scriptable picker boundary. It never touches a platform channel.
final class FakePickerAdapter implements PickerAdapter {
  /// Queued normal pick results: `String?` paths or thrown errors.
  final List<Object?> pickResults = <Object?>[];

  /// Queued lost-data payloads or thrown errors. An empty queue reads empty.
  final List<Object> lostResults = <Object>[];

  int pickCalls = 0;
  int lostCalls = 0;
  bool supports = true;
  Completer<void>? pickGate;
  Completer<void>? lostGate;
  FutureOr<void> Function()? onPick;
  FutureOr<void> Function()? onLost;

  @override
  bool get supportsLostDataRecovery => supports;

  @override
  Future<String?> pickImage(PickSource source) async {
    pickCalls++;
    await onPick?.call();
    final Completer<void>? gate = pickGate;
    if (gate != null) {
      await gate.future;
    }
    if (pickResults.isEmpty) {
      return null;
    }
    final Object? next = pickResults.removeAt(0);
    if (next is Exception) {
      throw next;
    }
    if (next is Error) {
      throw next;
    }
    return next as String?;
  }

  @override
  Future<LostPickData> retrieveLostData() async {
    lostCalls++;
    await onLost?.call();
    final Completer<void>? gate = lostGate;
    if (gate != null) {
      await gate.future;
    }
    if (lostResults.isEmpty) {
      return LostPickData.empty;
    }
    final Object next = lostResults.removeAt(0);
    if (next is LostPickData) {
      return next;
    }
    if (next is Exception) {
      throw next;
    }
    throw next as Error;
  }
}

/// Delegating media store that can record calls or force a cleanup outcome.
final class RecordingMediaStore implements MediaStore {
  RecordingMediaStore(this.inner);

  final MediaStore inner;
  int copyCalls = 0;
  int deleteCalls = 0;
  int canReadCalls = 0;
  MediaCleanupOutcome? forcedDeleteOutcome;
  bool? forcedCanRead;
  Object? canReadError;
  Object? ownershipError;
  Object? deleteError;
  Object? existsError;
  Object? inventoryError;
  FutureOr<void> Function()? onDelete;

  @override
  Future<StoredMedia> copyFrom(String sourcePath, {int? expectedLength}) {
    copyCalls++;
    return inner.copyFrom(sourcePath, expectedLength: expectedLength);
  }

  @override
  Future<MediaCleanupResult> delete(StoredMedia media) async {
    deleteCalls++;
    await onDelete?.call();
    final Object? error = deleteError;
    if (error != null) {
      throw error;
    }
    final MediaCleanupOutcome? forced = forcedDeleteOutcome;
    if (forced != null) {
      return MediaCleanupResult(forced);
    }
    return inner.delete(media);
  }

  int protectCalls = 0;
  Object? protectError;

  @override
  Future<void> protect(StoredMedia media) async {
    protectCalls++;
    final Object? error = protectError;
    if (error != null) {
      throw error;
    }
    return inner.protect(media);
  }

  @override
  Future<bool> exists(StoredMedia media) {
    final Object? error = existsError;
    if (error != null) {
      throw error;
    }
    return inner.exists(media);
  }

  @override
  Future<Uint8List> read(StoredMedia media) => inner.read(media);

  @override
  Future<bool> canRead(StoredMedia media) async {
    canReadCalls++;
    final Object? error = canReadError;
    if (error != null) {
      throw error;
    }
    final bool? forced = forcedCanRead;
    if (forced != null) {
      return forced;
    }
    return inner.canRead(media);
  }

  @override
  Future<String> ownershipId() {
    final Object? error = ownershipError;
    if (error != null) {
      throw error;
    }
    return inner.ownershipId();
  }

  @override
  Future<MediaInventory> inventory() {
    final Object? error = inventoryError;
    if (error != null) {
      throw error;
    }
    return inner.inventory();
  }

  @override
  Future<void> close() => inner.close();
}

/// Delegating journal store that can fail a chosen update with a typed error.
final class FaultyJournalStore implements JournalStore {
  FaultyJournalStore(this.inner);

  final JournalStore inner;
  Object? loadError;
  Object? updateError;
  Object? recoverError;
  int? failUpdateIndex;
  int updates = 0;

  @override
  Future<JournalSnapshot> load() {
    final Object? error = loadError;
    if (error != null) {
      loadError = null;
      return Future<JournalSnapshot>.error(error);
    }
    return inner.load();
  }

  @override
  Future<JournalSnapshot> update(
    JournalState Function(JournalState current) change,
  ) {
    final int index = updates++;
    final Object? error = updateError;
    if (error != null &&
        (failUpdateIndex == null || failUpdateIndex == index)) {
      updateError = null;
      return Future<JournalSnapshot>.error(error);
    }
    return inner.update(change);
  }

  @override
  Future<JournalSnapshot> recoverFromBackup() {
    final Object? error = recoverError;
    if (error != null) {
      return Future<JournalSnapshot>.error(error);
    }
    return inner.recoverFromBackup();
  }

  @override
  Future<void> close() => inner.close();
}

/// One private root with real journal and media stores, a fake picker, a
/// clock and deterministic ids.
final class CoordinatorHarness {
  CoordinatorHarness._({
    required this.sandbox,
    required this.journalRoot,
    required this.mediaRoot,
    required this.sourceRoot,
    required this.adapter,
    required this.clock,
    required this.ids,
    required this.requestTtl,
    required this.resolvedRetention,
  });

  final Directory sandbox;
  final Directory journalRoot;
  final Directory mediaRoot;
  final Directory sourceRoot;
  final FakePickerAdapter adapter;
  final TestClock clock;
  final SequentialIds ids;
  final Duration requestTtl;
  final Duration resolvedRetention;

  late RecoveryCoordinator coordinator;
  late FileJournalStore journal;
  late FileMediaStore media;
  RecordingMediaStore? recordingMedia;
  FaultyJournalStore? faultyJournal;

  static Future<CoordinatorHarness> create({
    DateTime? now,
    Duration requestTtl = const Duration(hours: 24),
    Duration resolvedRetention = const Duration(days: 7),
    JournalFaultInjector? journalFaults,
    MediaFaultInjector? mediaFaults,
    void Function(String permitFileName)? beforePermitReadForTest,
    MediaStore Function(MediaStore inner)? wrapMedia,
    JournalStore Function(JournalStore inner)? wrapJournal,
    bool initialize = true,
  }) async {
    final Directory sandbox = await Directory.systemTemp.createTemp(
      'picker_recovery_coordinator_',
    );
    final CoordinatorHarness harness = CoordinatorHarness._(
      sandbox: sandbox,
      journalRoot: Directory(joinPath(sandbox.path, 'journal')),
      mediaRoot: Directory(joinPath(sandbox.path, 'media')),
      sourceRoot: Directory(joinPath(sandbox.path, 'source')),
      adapter: FakePickerAdapter(),
      clock: TestClock(now ?? DateTime.utc(2026, 12, 20, 12)),
      ids: SequentialIds(),
      requestTtl: requestTtl,
      resolvedRetention: resolvedRetention,
    );
    await harness.sourceRoot.create(recursive: true);
    await harness.open(
      journalFaults: journalFaults,
      mediaFaults: mediaFaults,
      beforePermitReadForTest: beforePermitReadForTest,
      wrapMedia: wrapMedia,
      wrapJournal: wrapJournal,
      initialize: initialize,
    );
    return harness;
  }

  /// Rebuilds every store and the coordinator over the same roots.
  Future<void> restart({
    JournalFaultInjector? journalFaults,
    MediaFaultInjector? mediaFaults,
    void Function(String permitFileName)? beforePermitReadForTest,
    MediaStore Function(MediaStore inner)? wrapMedia,
    JournalStore Function(JournalStore inner)? wrapJournal,
    bool initialize = true,
  }) async {
    await coordinator.close();
    await open(
      journalFaults: journalFaults,
      mediaFaults: mediaFaults,
      beforePermitReadForTest: beforePermitReadForTest,
      wrapMedia: wrapMedia,
      wrapJournal: wrapJournal,
      initialize: initialize,
    );
  }

  Future<void> open({
    JournalFaultInjector? journalFaults,
    MediaFaultInjector? mediaFaults,
    void Function(String permitFileName)? beforePermitReadForTest,
    MediaStore Function(MediaStore inner)? wrapMedia,
    JournalStore Function(JournalStore inner)? wrapJournal,
    bool initialize = true,
  }) async {
    journal = FileJournalStore(journalRoot, faultInjector: journalFaults);
    final FileMediaStore fileMedia = FileMediaStore(
      mediaRoot,
      faultInjector: mediaFaults,
      beforePermitReadForTest: beforePermitReadForTest,
    );
    media = fileMedia;
    final MediaStore mediaStore = wrapMedia == null
        ? fileMedia
        : wrapMedia(fileMedia);
    recordingMedia = mediaStore is RecordingMediaStore ? mediaStore : null;
    final JournalStore journalStore = wrapJournal == null
        ? journal
        : wrapJournal(journal);
    faultyJournal = journalStore is FaultyJournalStore ? journalStore : null;
    coordinator = RecoveryCoordinator(
      directory: sandbox,
      journalStore: journalStore,
      mediaStore: mediaStore,
      adapter: adapter,
      clock: clock.call,
      idGenerator: ids.call,
      requestTtl: requestTtl,
      resolvedRetention: resolvedRetention,
    );
    if (initialize) {
      await coordinator.initialize();
    }
  }

  /// Writes a journal generation through the real store, as a previous
  /// process would have left it.
  Future<void> seed({
    Iterable<RequestRecord> requests = const <RequestRecord>[],
    Iterable<CandidateRecord> candidates = const <CandidateRecord>[],
  }) async {
    final FileJournalStore store = FileJournalStore(journalRoot);
    await store.load();
    await store.update(
      (JournalState current) =>
          current.withRecords(requests: requests, candidates: candidates),
    );
    await store.close();
  }

  /// Reads the committed journal without opening a competing store.
  Future<JournalState> readJournal() async {
    final File primary = File(joinPath(journalRoot.path, kJournalFileName));
    if (!await primary.exists()) {
      return JournalState.empty();
    }
    return JournalCodec.decode(await primary.readAsBytes()).state;
  }

  Future<MediaInventory> inventory() async {
    final FileMediaStore store = FileMediaStore(mediaRoot);
    try {
      return await store.inventory();
    } finally {
      await store.close();
    }
  }

  Future<File> source(String name, {List<int>? bytes, int length = 32}) async {
    final File file = File(joinPath(sourceRoot.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(
      bytes ??
          List<int>.generate(
            length,
            (int index) => (index * 31 + 7) % 256,
            growable: false,
          ),
      flush: true,
    );
    return file;
  }

  Future<void> dispose() async {
    try {
      await coordinator.close();
    } catch (_) {
      // A test may already have closed or broken the coordinator.
    }
    try {
      await sandbox.delete(recursive: true);
    } on FileSystemException {
      // Windows can keep a handle briefly; the temp root is disposable.
    }
  }
}
