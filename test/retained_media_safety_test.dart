import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/journal/file_journal_store.dart';
import 'package:picker_recovery/src/journal/journal_codec.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';
import 'package:picker_recovery/src/media/file_media_store.dart';

import 'recovery_coordinator_test.dart'
    show pendingRequest, lostImage, mediaFile;
import 'support/recovery_fakes.dart';

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

JournalDocument _decode(File f) => JournalCodec.decode(f.readAsBytesSync());
File _primary(CoordinatorHarness h) =>
    File(joinPath(h.journalRoot.path, kJournalFileName));
File _backup(CoordinatorHarness h) =>
    File(joinPath(h.journalRoot.path, kJournalBackupFileName));

Future<(String id, StoredMedia original)> _recoverPending(
  CoordinatorHarness h, {
  String requestId = 'req_1',
  List<int>? bytes,
}) async {
  final source = await h.source('single.png', bytes: bytes ?? png);
  h.adapter.lostResults.add(lostImage(source.path));
  final report = await h.coordinator.recoverLostData();
  expect(report.persistenceDegraded, false);
  final candidate = report.newCandidates.single;
  expect(candidate.copyState, CopyState.complete);
  return (candidate.id, report.outstanding.single.media!);
}

Future<void> _seedPending(
  CoordinatorHarness h, {
  String requestId = 'req_1',
}) async {
  await h.coordinator.close();
  await h.seed(requests: [pendingRequest(requestId)]);
  await h.open();
}

void main() {
  group('retained media safety', () {
    test('ordinary unresolved accept deletes new-layout media', () async {
      final h = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12, 30),
        initialize: false,
      );
      addTearDown(() async => h.coordinator.close());
      await _seedPending(h);
      final (id, original) = await _recoverPending(h);
      final disk = mediaFile(h, original);
      expect(disk.existsSync(), true);
      final accepted = await h.coordinator.accept(id, requestId: 'req_1');
      expect(accepted.status, ResolutionStatus.resolved);
      expect(disk.existsSync(), false);
      await expectLater(
        () => h.coordinator.readMedia(original),
        throwsA(isA<MediaAccessException>()),
      );
    });

    test(
      'ordinary unresolved discard deletes new-layout media after restart',
      () async {
        final h = await CoordinatorHarness.create(
          now: DateTime.utc(2026, 12, 20, 12, 30),
          initialize: false,
        );
        addTearDown(() async => h.coordinator.close());
        await _seedPending(h);
        final (id, original) = await _recoverPending(h);
        final disk = mediaFile(h, original);
        await h.restart();
        final discarded = await h.coordinator.discard(id);
        expect(discarded.status, ResolutionStatus.resolved);
        expect(disk.existsSync(), false);
      },
    );

    test(
      'retained replay survives discard and cleanup after restart',
      () async {
        final h = await CoordinatorHarness.create(
          now: DateTime.utc(2026, 12, 20, 12, 30),
          initialize: false,
        );
        addTearDown(() async => h.coordinator.close());
        await _seedPending(h);
        final (id, original) = await _recoverPending(h);
        final disk = mediaFile(h, original);
        final retained = await h.coordinator.retain(id);
        expect(retained.status, ResolutionStatus.resolved);
        final handle = retained.media!;
        await h.coordinator.close();
        final vault = h.sandbox.parent.createTempSync('preserved_');
        File(_primary(h).path)
            .renameSync(joinPath(vault.path, 'retained.json'));
        await h.open();
        await h.coordinator.recoverJournalFromBackup();
        final discarded = await h.coordinator.discard(id);
        expect(discarded.status, ResolutionStatus.mediaCleanupFailed);
        expect(discarded.media, handle);
        expect(disk.readAsBytesSync(), png);
        expect(await h.coordinator.readMedia(handle), png);
        final cleanup = await h.coordinator.cleanup();
        expect(cleanup.mediaCleanupRefusedCandidateIds, contains(id));
        expect(disk.readAsBytesSync(), png);
        await h.restart();
        expect(disk.readAsBytesSync(), png);
        expect(await h.coordinator.readMedia(handle), png);
      },
    );

    test(
      'legacy 0.1.0 layout media remains readable and deletion is refused',
      () async {
        final h = await CoordinatorHarness.create(
          now: DateTime.utc(2026, 12, 20, 12, 30),
          initialize: false,
        );
        addTearDown(() async => h.coordinator.close());
        // Create a genuine legacy media file by writing directly using old layout.
        final ownerId = await h.media.ownershipId();
        final objects = Directory(
          joinPath(h.mediaRoot.path, kMediaObjectsDirectoryName),
        )..createSync(recursive: true);
        final legacy = File(
          joinPath(objects.path, '00112233445566778899aabbccddeeff.media'),
        );
        legacy.writeAsBytesSync(png, flush: true);
        final legacyMedia = StoredMedia(
          relativePath: 'objects/00112233445566778899aabbccddeeff.media',
          length: png.length,
          ownerId: ownerId,
        );
        expect(await h.coordinator.readMedia(legacyMedia), png);

        // Seed a pending request and an unresolved candidate referencing the legacy media.
        await h.coordinator.close();
        final req = pendingRequest('req_legacy');
        final store = FileJournalStore(h.journalRoot);
        await store.load();
        await store.update(
          (_) => JournalState(
            requests: [req],
            candidates: [
              CandidateRecord(
                id: 'cand_legacy',
                recoveredAt: DateTime.utc(2026, 12, 20, 12, 0),
                outcome: CandidateOutcome.candidate,
                contexts: [
                  CandidateContext(
                    requestId: req.id,
                    context: req.context,
                    requestedAt: req.requestedAt,
                    expiresAt: req.expiresAt,
                  ),
                ],
                media: StoredMedia(
                  relativePath: legacyMedia.relativePath,
                  length: legacyMedia.length,
                ),
                copyState: CopyState.complete,
              ),
            ],
          ),
        );
        await store.close();
        await h.open();
        final discarded = await h.coordinator.discard('cand_legacy');
        expect(discarded.status, ResolutionStatus.mediaCleanupFailed);
        expect(discarded.media?.relativePath, legacyMedia.relativePath);
        expect(legacy.readAsBytesSync(), png);
        expect(await h.coordinator.readMedia(legacyMedia), png);
        final cleanup = await h.coordinator.cleanup();
        expect(
          cleanup.mediaCleanupRefusedCandidateIds,
          contains('cand_legacy'),
        );
        expect(legacy.readAsBytesSync(), png);
      },
    );

    test(
      'new-layout media in same root as legacy remains disposable',
      () async {
        final h = await CoordinatorHarness.create(
          now: DateTime.utc(2026, 12, 20, 12, 30),
          initialize: false,
        );
        addTearDown(() async => h.coordinator.close());
        final ownerId = await h.media.ownershipId();
        final objects = Directory(
          joinPath(h.mediaRoot.path, kMediaObjectsDirectoryName),
        )..createSync(recursive: true);
        final legacy = File(
          joinPath(objects.path, '00112233445566778899aabbccddeeff.media'),
        );
        legacy.writeAsBytesSync(png, flush: true);
        await _seedPending(h, requestId: 'req_new');
        final (id, original) = await _recoverPending(h, requestId: 'req_new');
        final disk = mediaFile(h, original);
        expect(disk.existsSync(), true);
        final accepted = await h.coordinator.accept(id, requestId: 'req_new');
        expect(accepted.status, ResolutionStatus.resolved);
        expect(disk.existsSync(), false);
        expect(legacy.readAsBytesSync(), png);
        final legacyMedia = StoredMedia(
          relativePath: 'objects/00112233445566778899aabbccddeeff.media',
          length: png.length,
          ownerId: ownerId,
        );
        expect(await h.coordinator.readMedia(legacyMedia), png);
      },
    );

    test('protected permit blocks deletion even after journal replayed to unresolved', () async {
      final h = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12, 30),
        initialize: false,
      );
      addTearDown(() async => h.coordinator.close());
      await _seedPending(h);
      final (id, original) = await _recoverPending(h);
      final disk = mediaFile(h, original);
      final retained = await h.coordinator.retain(id);
      expect(retained.status, ResolutionStatus.resolved);
      // Simulate crash: restore unresolved journal but keep protected sidecar.
      await h.coordinator.close();
      final state = _decode(_backup(h)).state; // backup is unresolved gen
      // Actually after retain, primary has retained and backup has unresolved. Recreate primary as unresolved.
      final unresolved = JournalCodec.encode(
        JournalDocument(
          state: state,
          generation: _decode(_primary(h)).generation + 1,
        ),
      );
      _primary(h).writeAsBytesSync(unresolved, flush: true);
      await h.open();
      final accepted = await h.coordinator.accept(id, requestId: 'req_1');
      expect(accepted.status, ResolutionStatus.mediaCleanupFailed);
      expect(disk.readAsBytesSync(), png);
    });

    test(
      'cleanup retry reports refused then remains when still protected',
      () async {
        final h = await CoordinatorHarness.create(
          now: DateTime.utc(2026, 12, 20, 12, 30),
          initialize: false,
        );
        addTearDown(() async => h.coordinator.close());
        await _seedPending(h);
        final (id, original) = await _recoverPending(h);
        final disk = mediaFile(h, original);
        await h.coordinator.retain(id);
        // rollback to unresolved and discard -> refused
        await h.coordinator.close();
        final backupState = _decode(_backup(h)).state;
        final unresolved = JournalCodec.encode(
          JournalDocument(
            state: backupState,
            generation: _decode(_primary(h)).generation + 1,
          ),
        );
        _primary(h).writeAsBytesSync(unresolved, flush: true);
        await h.open();
        final discard = await h.coordinator.discard(id);
        expect(discard.status, ResolutionStatus.mediaCleanupFailed);
        final cleanup1 = await h.coordinator.cleanup();
        expect(cleanup1.mediaCleanupRefusedCandidateIds, contains(id));
        final cleanup2 = await h.coordinator.cleanup();
        expect(cleanup2.mediaCleanupRefusedCandidateIds, contains(id));
        expect(disk.readAsBytesSync(), png);
      },
    );

    test('unlinked new-layout inventory is reported not deleted', () async {
      final h = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12, 30),
        initialize: false,
      );
      addTearDown(() async => h.coordinator.close());
      // Create an orphan media+permit pair manually (like interrupted publish).
      final ownerId = await h.media.ownershipId();
      final objects = Directory(
        joinPath(h.mediaRoot.path, kMediaObjectsDirectoryName),
      )..createSync(recursive: true);
      final mediaName = '00112233445566778899aabbccddeeff.p1.media';
      final rightName = '00112233445566778899aabbccddeeff.p1.right';
      File(joinPath(objects.path, mediaName))
          .writeAsBytesSync(png, flush: true);
      File(joinPath(objects.path, rightName)).writeAsStringSync(
        '{"format":1,"length":${png.length},"ownerId":"$ownerId","relativePath":"objects/$mediaName","state":"deletable"}',
        flush: true,
      );
      final report = await h.coordinator.cleanup();
      expect(
        report.unreferencedMedia.any(
          (m) => m.relativePath == 'objects/$mediaName',
        ),
        true,
      );
      expect(File(joinPath(objects.path, mediaName)).existsSync(), true);
      expect(File(joinPath(objects.path, rightName)).existsSync(), true);
    });
  });
}
