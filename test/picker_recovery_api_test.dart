import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// Only the public entry point is imported for package APIs.
import 'package:picker_recovery/picker_recovery.dart';

/// Deterministic stand-in for the installed picker implementation.
final class FakeImagePickerPlatform extends ImagePickerPlatform {
  XFile? pickResult;
  Completer<void>? pickGate;
  Completer<void>? pickLaunched;
  final List<ImageSource> pickSources = <ImageSource>[];
  LostDataResponse lostResult = LostDataResponse.empty();
  int lostCalls = 0;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    pickSources.add(source);
    final Completer<void>? launched = pickLaunched;
    if (launched != null && !launched.isCompleted) {
      launched.complete();
    }
    final Completer<void>? gate = pickGate;
    if (gate != null) {
      await gate.future;
    }
    return pickResult;
  }

  @override
  Future<LostDataResponse> getLostData() async {
    lostCalls++;
    return lostResult;
  }
}

/// Deterministic stand-in for the platform application support directory.
final class FakePathProviderPlatform extends PathProviderPlatform {
  FakePathProviderPlatform(this.supportPath);

  final String supportPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
}

/// A platform whose application support directory cannot be resolved.
final class FailingPathProviderPlatform extends PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async {
    throw MissingPluginException('no path provider');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ImagePickerPlatform original;
  late FakeImagePickerPlatform fake;

  setUp(() {
    original = ImagePickerPlatform.instance;
    fake = FakeImagePickerPlatform();
    ImagePickerPlatform.instance = fake;
  });

  tearDown(() {
    ImagePickerPlatform.instance = original;
  });

  Future<Directory> privateRoot() async {
    final Directory root = await Directory.systemTemp.createTemp(
      'picker_recovery_api_',
    );
    addTearDown(() async {
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        // Windows may keep a handle briefly; the temp root is disposable.
      }
    });
    return root;
  }

  Uint8List fixtureBytes([int length = 257]) => Uint8List.fromList(
    List<int>.generate(length, (int index) => (index * 7) % 256),
  );

  Future<File> sourceFile(Uint8List bytes) async {
    final Directory directory = await Directory.systemTemp.createTemp(
      'picker_recovery_source_',
    );
    addTearDown(() async {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        // Ignore a late Windows handle.
      }
    });
    final File file = File(
      '${directory.path}${Platform.pathSeparator}photo.jpg',
    );
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  /// Finds journal documents by content, never by an internal path.
  Future<List<File>> findJournals(Directory root) async {
    final List<File> journals = <File>[];
    await for (final FileSystemEntity entity in root.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) {
        continue;
      }
      try {
        final Object? json = jsonDecode(await entity.readAsString());
        if (json is Map<String, Object?> && json.containsKey('schemaVersion')) {
          journals.add(entity);
        }
      } on FormatException {
        continue;
      }
    }
    if (journals.isEmpty) {
      throw StateError('journal file not found');
    }
    return journals;
  }

  /// Simulates a process death during a pick, then opens the next process.
  ///
  /// The previous instance cannot be closed while its pick is in flight, so
  /// its pending future is completed at teardown. This is a test of durable
  /// state, not of a real Android process kill.
  Future<PickerRecovery> restartWithPendingPick(Directory root) async {
    final Completer<void> gate = Completer<void>();
    final Completer<void> launched = Completer<void>();
    fake.pickGate = gate;
    fake.pickLaunched = launched;
    final PickerRecovery previous = PickerRecovery(directory: root);
    await previous.initialize();
    unawaited(
      previous.pickImage(
        source: PickSource.gallery,
        context: PickContext(key: 'draft-1/receipt'),
      ),
    );
    await launched.future;
    addTearDown(() async {
      if (!gate.isCompleted) {
        gate.complete();
      }
      await previous.close();
    });

    final PickerRecovery current = PickerRecovery(directory: root);
    await current.initialize();
    addTearDown(current.close);
    return current;
  }

  test(
    'a lost image survives restart, source removal and reconstruction',
    () async {
      final Directory root = await privateRoot();
      final Uint8List bytes = fixtureBytes();
      final File source = await sourceFile(bytes);

      final PickerRecovery current = await restartWithPendingPick(root);

      // Inspection after restart reads durable state only.
      final RecoveryReport before = await current.inspectOutstanding();
      expect(before.pendingPicks, hasLength(1));
      expect(before.outstanding, isEmpty);
      expect(fake.lostCalls, 0);

      fake.lostResult = LostDataResponse(
        file: XFile(source.path),
        files: <XFile>[XFile(source.path)],
        type: RetrieveType.image,
      );
      final RecoveryReport recovered = await current.recoverLostData();

      expect(fake.lostCalls, 1);
      expect(recovered.newCandidates, hasLength(1));
      expect(recovered.upstreamEmpty, isFalse);
      final RecoveredCandidate candidate = recovered.outstanding.single;
      expect(candidate.outcome, CandidateOutcome.candidate);
      expect(candidate.copyState, CopyState.complete);
      expect(candidate.media, isNotNull);
      expect(await current.readMedia(candidate.media!), bytes);

      final String requestId = recovered.pendingPicks.single.requestId;
      // The host must still confirm the association explicitly.
      await expectLater(
        current.accept(candidate.id, requestId: 'not-a-context'),
        throwsA(isA<ArgumentError>()),
      );

      // The upstream source is gone; the durable copy is not.
      await source.delete();
      await current.close();

      final PickerRecovery reconstructed = PickerRecovery(directory: root);
      await reconstructed.initialize();
      addTearDown(reconstructed.close);
      final RecoveryReport afterRestart = await reconstructed
          .inspectOutstanding();

      expect(afterRestart.outstanding.single.id, candidate.id);
      expect(afterRestart.outstanding.single.media, candidate.media);
      expect(await reconstructed.readMedia(candidate.media!), bytes);

      final ResolutionResult accepted = await reconstructed.accept(
        candidate.id,
        requestId: requestId,
      );
      expect(accepted.status, ResolutionStatus.resolved);
      await expectLater(
        reconstructed.readMedia(candidate.media!),
        throwsA(isA<MediaAccessException>()),
      );
      expect((await reconstructed.inspectOutstanding()).outstanding, isEmpty);
    },
  );

  test(
    'an empty read preserves the request and a later file recovers it',
    () async {
      final Directory root = await privateRoot();
      final Uint8List bytes = fixtureBytes(64);
      final File source = await sourceFile(bytes);
      final PickerRecovery current = await restartWithPendingPick(root);

      final RecoveryReport empty = await current.recoverLostData();
      expect(empty.upstreamEmpty, isTrue);
      expect(empty.pendingPicks, hasLength(1));
      expect(empty.outstanding, isEmpty);

      fake.lostResult = LostDataResponse(
        files: <XFile>[XFile(source.path)],
        type: RetrieveType.image,
      );
      final RecoveryReport later = await current.recoverLostData();

      expect(fake.lostCalls, 2);
      expect(later.outstanding.single.copyState, CopyState.complete);
      expect(await current.readMedia(later.outstanding.single.media!), bytes);
    },
  );

  test(
    'a failed copy is neither accepted nor retained, only discarded',
    () async {
      final Directory root = await privateRoot();
      final PickerRecovery current = await restartWithPendingPick(root);
      fake.lostResult = LostDataResponse(
        files: <XFile>[XFile('/missing/never-existed.jpg')],
        type: RetrieveType.image,
      );

      final RecoveryReport report = await current.recoverLostData();
      final RecoveredCandidate candidate = report.outstanding.single;
      expect(candidate.copyState, CopyState.failed);
      expect(candidate.media, isNull);

      expect(
        (await current.accept(
          candidate.id,
          requestId: report.pendingPicks.single.requestId,
        )).status,
        ResolutionStatus.mediaUnavailable,
      );
      expect(
        (await current.retain(candidate.id)).status,
        ResolutionStatus.mediaUnavailable,
      );
      expect(
        (await current.inspectOutstanding()).outstanding.single.id,
        candidate.id,
      );

      expect(
        (await current.discard(candidate.id)).status,
        ResolutionStatus.resolved,
      );
      expect((await current.inspectOutstanding()).outstanding, isEmpty);
    },
  );

  test('multiple upstream files become one explicit conflict', () async {
    final Directory root = await privateRoot();
    final PickerRecovery current = await restartWithPendingPick(root);
    fake.lostResult = LostDataResponse(
      files: <XFile>[XFile('/cache/a.jpg'), XFile('/cache/b.jpg')],
      type: RetrieveType.image,
    );

    final RecoveryReport report = await current.recoverLostData();
    final RecoveredCandidate candidate = report.outstanding.single;

    expect(candidate.outcome, CandidateOutcome.conflicting);
    expect(candidate.copyState, CopyState.failed);
    expect(candidate.media, isNull);
    expect(
      (await current.retain(candidate.id)).status,
      ResolutionStatus.mediaUnavailable,
    );
    expect(
      (await current.discard(candidate.id)).status,
      ResolutionStatus.resolved,
    );
  });

  test('retained media stays readable across restart and cleanup', () async {
    final Directory root = await privateRoot();
    final Uint8List bytes = fixtureBytes(96);
    final File source = await sourceFile(bytes);
    final PickerRecovery current = await restartWithPendingPick(root);
    fake.lostResult = LostDataResponse(
      files: <XFile>[XFile(source.path)],
      type: RetrieveType.image,
    );
    final RecoveryReport report = await current.recoverLostData();
    final RecoveredCandidate candidate = report.outstanding.single;

    final ResolutionResult retained = await current.retain(candidate.id);
    expect(retained.status, ResolutionStatus.resolved);
    expect(retained.media, candidate.media);
    expect(
      (await current.retain(candidate.id)).status,
      ResolutionStatus.alreadyResolved,
    );

    await source.delete();
    await current.close();

    final PickerRecovery reconstructed = PickerRecovery(directory: root);
    await reconstructed.initialize();
    addTearDown(reconstructed.close);

    final CleanupReport cleanup = await reconstructed.cleanup();
    expect(cleanup.unreferencedMedia, isEmpty);
    expect(await reconstructed.readMedia(retained.media!), bytes);
    // A retained record is resolved; discard must not delete caller media.
    expect(
      (await reconstructed.discard(candidate.id)).status,
      ResolutionStatus.alreadyResolved,
    );
    expect(await reconstructed.readMedia(retained.media!), bytes);
  });

  test('unsupported platforms never read lost data', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });
    final Directory root = await privateRoot();
    final PickerRecovery recovery = PickerRecovery(directory: root);
    await recovery.initialize();
    addTearDown(recovery.close);
    fake.pickResult = XFile('/tmp/photo.png');

    expect(fake.lostCalls, 0);
    final PickOutcome picked = await recovery.pickImage(
      source: PickSource.gallery,
      context: PickContext(key: 'draft-2/avatar'),
    );
    expect(picked, isA<PickCompleted>());
    expect(fake.pickSources.single, ImageSource.gallery);

    final RecoveryReport report = await recovery.recoverLostData();

    expect(report.blocked, RecoveryBlock.platformUnsupported);
    expect(report.upstreamAvailable, isFalse);
    expect(fake.lostCalls, 0);
  });

  test('close is idempotent and later operations fail', () async {
    final Directory root = await privateRoot();
    final PickerRecovery recovery = PickerRecovery(directory: root);
    await recovery.initialize();

    await recovery.close();
    await recovery.close();

    await expectLater(
      recovery.inspectOutstanding(),
      throwsA(isA<StateError>()),
    );
  });

  test('initialize is idempotent and refused after close', () async {
    final Directory root = await privateRoot();
    final PickerRecovery recovery = PickerRecovery(directory: root);

    await recovery.initialize();
    await recovery.initialize();
    await recovery.close();

    expect(recovery.initialize, throwsA(isA<StateError>()));
  });

  test('close during initialize releases the owner', () async {
    final Directory root = await privateRoot();
    final PickerRecovery recovery = PickerRecovery(directory: root);

    final Future<void> opening = recovery.initialize();
    final Future<void> closing = recovery.close();

    await expectLater(opening, throwsA(isA<StateError>()));
    await closing;
  });

  test('the default root is the application support directory', () async {
    final Directory support = await privateRoot();
    final PathProviderPlatform originalProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = FakePathProviderPlatform(support.path);
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
    });
    final Directory root = Directory(
      '${support.path}${Platform.pathSeparator}picker_recovery',
    );
    expect(root.existsSync(), isFalse);

    final PickerRecovery recovery = PickerRecovery();
    await recovery.initialize();
    addTearDown(recovery.close);
    fake.pickResult = null;
    expect(
      await recovery.pickImage(
        source: PickSource.camera,
        context: PickContext(key: 'draft-3/photo'),
      ),
      isA<PickCancelled>(),
    );

    expect(root.existsSync(), isTrue);
    expect(
      Directory('${root.path}${Platform.pathSeparator}journal').listSync(),
      isNotEmpty,
    );
  });

  test('abandon and explicit backup recovery are available', () async {
    final Directory root = await privateRoot();
    final PickerRecovery current = await restartWithPendingPick(root);
    final RecoveryReport report = await current.inspectOutstanding();

    expect(
      (await current.abandon(report.pendingPicks.single.requestId)).status,
      ResolutionStatus.resolved,
    );
    await current.recoverJournalFromBackup();
    expect((await current.inspectOutstanding()).pendingPicks, isEmpty);
  });

  test('an operation before initialize fails without side effects', () async {
    final Directory root = await privateRoot();
    final PickerRecovery recovery = PickerRecovery(directory: root);
    addTearDown(recovery.close);

    await expectLater(recovery.recoverLostData(), throwsA(isA<StateError>()));
    expect(fake.lostCalls, 0);
  });

  test('a constructed reference is not a read handle', () async {
    final Directory root = await privateRoot();
    final Uint8List bytes = fixtureBytes(32);
    final File source = await sourceFile(bytes);
    final PickerRecovery current = await restartWithPendingPick(root);
    fake.lostResult = LostDataResponse(
      files: <XFile>[XFile(source.path)],
      type: RetrieveType.image,
    );
    final RecoveryReport report = await current.recoverLostData();
    final StoredMedia issued = report.outstanding.single.media!;
    final StoredMedia constructed = StoredMedia(
      relativePath: issued.relativePath,
      length: issued.length,
    );

    await expectLater(
      current.readMedia(constructed),
      throwsA(isA<MediaAccessException>()),
    );
  });

  test('a path provider failure is a public storage error', () async {
    final PathProviderPlatform original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = FailingPathProviderPlatform();
    addTearDown(() {
      PathProviderPlatform.instance = original;
    });
    final PickerRecovery recovery = PickerRecovery();
    addTearDown(recovery.close);

    await expectLater(
      recovery.initialize(),
      throwsA(
        isA<RecoveryStorageException>().having(
          (RecoveryStorageException error) => error.reason,
          'reason',
          RecoveryStorageFailure.unavailable,
        ),
      ),
    );
  });

  test('a future journal version is a public storage error', () async {
    final Directory root = await privateRoot();
    final PickerRecovery setup = PickerRecovery(directory: root);
    await setup.initialize();
    await setup.pickImage(
      source: PickSource.camera,
      context: PickContext(key: 'draft-4/photo'),
    );
    await setup.close();
    final File journal = (await findJournals(root)).first;
    final Map<String, Object?> json =
        jsonDecode(await journal.readAsString()) as Map<String, Object?>;
    json['schemaVersion'] = 99;
    await journal.writeAsString(jsonEncode(json));

    final PickerRecovery recovery = PickerRecovery(directory: root);
    addTearDown(recovery.close);

    await expectLater(
      recovery.initialize(),
      throwsA(
        isA<RecoveryStorageException>().having(
          (RecoveryStorageException error) => error.reason,
          'reason',
          RecoveryStorageFailure.unsupportedVersion,
        ),
      ),
    );
    // The future document is preserved.
    expect(
      (jsonDecode(await journal.readAsString())
          as Map<String, Object?>)['schemaVersion'],
      99,
    );
  });

  test('a corrupt journal is a public storage error', () async {
    final Directory root = await privateRoot();
    final PickerRecovery setup = PickerRecovery(directory: root);
    await setup.initialize();
    await setup.pickImage(
      source: PickSource.camera,
      context: PickContext(key: 'draft-5/photo'),
    );
    await setup.close();
    final List<File> journals = await findJournals(root);
    for (final File journal in journals) {
      await journal.writeAsString('{broken');
    }

    final PickerRecovery recovery = PickerRecovery(directory: root);
    addTearDown(recovery.close);

    await expectLater(
      recovery.initialize(),
      throwsA(
        isA<RecoveryStorageException>().having(
          (RecoveryStorageException error) => error.reason,
          'reason',
          RecoveryStorageFailure.corrupted,
        ),
      ),
    );
    for (final File journal in journals) {
      expect(await journal.readAsString(), '{broken');
    }
  });
}
