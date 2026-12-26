import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/journal/file_journal_store.dart';
import 'package:picker_recovery/src/journal/journal_codec.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';
import 'package:picker_recovery/src/media/file_media_store.dart';
import 'package:picker_recovery/src/media/media_exceptions.dart';
import 'package:picker_recovery/src/media/media_store.dart';

import 'recovery_coordinator_test.dart'
    show pendingRequest, lostImage, mediaFile;
import 'support/legacy_media_fixture.dart';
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
  group('retained media policy acceptance', () {
    test(
      'retain fails when protect cannot commit before journal write',
      () async {
        final h = await CoordinatorHarness.create(
          now: DateTime.utc(2026, 12, 20, 12, 30),
          initialize: false,
        );
        addTearDown(() async => h.coordinator.close());
        await _seedPending(h);
        final (id, original) = await _recoverPending(h);
        final disk = mediaFile(h, original);
        // Make sidecar path a directory so protect rename fails.
        final sidecar = File(disk.path.replaceFirst('.p1.media', '.p1.right'));
        final sidecarBytes = sidecar.readAsBytesSync();
        sidecar.deleteSync();
        Directory(sidecar.path).createSync();
        await expectLater(
          () => h.coordinator.retain(id),
          throwsA(isA<RecoveryStorageException>()),
        );
        // Journal must not have committed retained.
        final doc = _decode(_primary(h));
        final record = doc.state.candidates.singleWhere((c) => c.id == id);
        expect(
          record.resolution,
          anyOf(isNull, CandidateResolution.unresolved),
        );
        // Restore sidecar to see actual state; file still exists.
        Directory(sidecar.path).deleteSync();
        sidecar.writeAsBytesSync(sidecarBytes, flush: true);
        expect(disk.readAsBytesSync(), png);
      },
    );

    test('protected permit missing/malformed/wrong-owner/unsupported/mismatched refuses deletion but read still works', () async {
      final h = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12, 30),
        initialize: false,
      );
      addTearDown(() async => h.coordinator.close());
      await _seedPending(h);
      final (id, original) = await _recoverPending(h);
      final disk = mediaFile(h, original);
      final sidecar = File(disk.path.replaceFirst('.p1.media', '.p1.right'));
      final good = sidecar.readAsStringSync();

      Future<void> expectRefused(String name, void Function() mutate) async {
        mutate();
        final r = await h.coordinator.discard(id);
        expect(r.status, ResolutionStatus.mediaCleanupFailed, reason: name);
        expect(disk.existsSync(), true, reason: name);
        expect(await h.coordinator.readMedia(original), png, reason: name);
        // restore unresolved for next case
        await h.coordinator.close();
        final backupState = _decode(_backup(h)).state;
        final unresolved = JournalCodec.encode(
          JournalDocument(
            state: backupState,
            generation: _decode(_primary(h)).generation + 100,
          ),
        );
        _primary(h).writeAsBytesSync(unresolved, flush: true);
        sidecar.writeAsStringSync(good, flush: true);
        await h.open();
      }

      // missing
      await expectRefused('missing', () {
        if (sidecar.existsSync()) sidecar.deleteSync();
      });
      // malformed
      await expectRefused('malformed', () {
        sidecar.writeAsStringSync('{nope', flush: true);
      });
      // wrong owner
      await expectRefused('wrong-owner', () {
        sidecar.writeAsStringSync(
          '{"format":1,"length":${png.length},"ownerId":"00000000000000000000000000000000","relativePath":"${original.relativePath}","state":"deletable"}',
          flush: true,
        );
      });
      // mismatched length
      await expectRefused('mismatched-length', () {
        sidecar.writeAsStringSync(
          '{"format":1,"length":999,"ownerId":"${original.ownerId}","relativePath":"${original.relativePath}","state":"deletable"}',
          flush: true,
        );
      });
      // unsupported format
      await expectRefused('unsupported', () {
        sidecar.writeAsStringSync(
          '{"format":2,"length":${png.length},"ownerId":"${original.ownerId}","relativePath":"${original.relativePath}","state":"deletable"}',
          flush: true,
        );
      });
      // conflicting relative path
      await expectRefused('conflicting-path', () {
        sidecar.writeAsStringSync(
          '{"format":1,"length":${png.length},"ownerId":"${original.ownerId}","relativePath":"objects/other.p1.media","state":"deletable"}',
          flush: true,
        );
      });
    });

    test('journal rejects duplicate media path (conflicting live reference shape impossible)', () {
      final req = pendingRequest('req_a');
      final media = StoredMedia(
        relativePath: 'objects/00112233445566778899aabbccddeeff.p1.media',
        length: png.length,
        ownerId: '7aa8409f10df745ebe359a0e1575e07e',
      );
      final a = CandidateRecord(
        id: 'a',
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
        media: media,
        copyState: CopyState.complete,
      );
      final b = CandidateRecord(
        id: 'b',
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
        media: media,
        copyState: CopyState.complete,
      );
      expect(
        () => JournalState(requests: [req], candidates: [a, b]),
        throwsArgumentError,
      );
    });

    test('protect temp collision leaves sentinel bytes and protect fails without commit', () async {
      final h = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12, 30),
        initialize: false,
      );
      addTearDown(() async => h.coordinator.close());
      await _seedPending(h);
      final (id, original) = await _recoverPending(h);
      final disk = mediaFile(h, original);
      final sidecar = File(disk.path.replaceFirst('.p1.media', '.p1.right'));
      final beforePermit = sidecar.readAsBytesSync();
      final sentinel = List<int>.filled(64, 0x5A);
      const tempName = 'collision.tmp';
      final temp = File(joinPath(sidecar.parent.path, tempName));
      temp.writeAsBytesSync(sentinel, flush: true);

      final media = FileMediaStore(
        h.mediaRoot,
        protectTempNameForTest: (_) => tempName,
      );
      final owned = StoredMedia(
        relativePath: original.relativePath,
        length: original.length,
        ownerId: await media.ownershipId(),
      );
      await expectLater(
        () => media.protect(owned),
        throwsA(isA<MediaException>()),
      );

      expect(
        temp.readAsBytesSync(),
        sentinel,
      ); // pre-existing sentinel not owned/deleted
      expect(disk.readAsBytesSync(), png);
      expect(sidecar.readAsBytesSync(), beforePermit);

      // unrelated: journal still unresolved (no retain committed in this test)
      final doc = _decode(_primary(h));
      final record = doc.state.candidates.singleWhere((c) => c.id == id);
      expect(record.resolution, anyOf(isNull, CandidateResolution.unresolved));
    });

    test('missing or mismatched owner identity cannot authorize deletion of present protected-format object', () async {
      final h = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12, 30),
        initialize: false,
      );
      addTearDown(() async => h.coordinator.close());
      await _seedPending(h);
      final (_, original) = await _recoverPending(h);
      final disk = mediaFile(h, original);
      final store = FileMediaStore(h.mediaRoot);
      final missingOwner = StoredMedia(
        relativePath: original.relativePath,
        length: original.length,
      );
      expect(
        (await store.delete(missingOwner)).outcome,
        MediaCleanupOutcome.refused,
      );
      expect(disk.existsSync(), true);
      final wrongOwner = StoredMedia(
        relativePath: original.relativePath,
        length: original.length,
        ownerId: '00000000000000000000000000000000',
      );
      expect(
        (await store.delete(wrongOwner)).outcome,
        MediaCleanupOutcome.refused,
      );
      expect(disk.existsSync(), true);
    });

    test('present image with missing/invalid/oversized permission is refused and preserved; only absent image is alreadyAbsent', () async {
      final h = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12, 30),
        initialize: false,
      );
      addTearDown(() async => h.coordinator.close());
      await _seedPending(h);
      final (_, original) = await _recoverPending(h);
      final disk = mediaFile(h, original);
      final sidecar = File(disk.path.replaceFirst('.p1.media', '.p1.right'));
      final store = FileMediaStore(h.mediaRoot);

      sidecar.deleteSync();
      expect(
        (await store.delete(original)).outcome,
        MediaCleanupOutcome.refused,
      );
      expect(disk.existsSync(), true);

      sidecar.writeAsStringSync('not json', flush: true);
      expect(
        (await store.delete(original)).outcome,
        MediaCleanupOutcome.refused,
      );
      expect(disk.existsSync(), true);

      sidecar.writeAsBytesSync(
        List<int>.filled(513, 65),
        flush: true,
      ); // oversized
      expect(
        (await store.delete(original)).outcome,
        MediaCleanupOutcome.refused,
      );
      expect(disk.existsSync(), true);

      disk.deleteSync();
      sidecar.deleteSync();
      expect(
        (await store.delete(original)).outcome,
        MediaCleanupOutcome.alreadyAbsent,
      );
    });

    test('legacy unpermitted retained root upgrades: bytes readable, replayed discard refuses deletion', () async {
      final h = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12, 30),
        initialize: false,
      );
      addTearDown(() async => h.coordinator.close());
      await h.coordinator.close();
      for (final dir in [h.journalRoot, h.mediaRoot, h.sourceRoot]) {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
        dir.createSync(recursive: true);
      }
      LegacyMediaFixture.materialize(h.sandbox);
      await h.open();
      final id = LegacyMediaFixture.candidateId;
      final media = StoredMedia(
        relativePath: LegacyMediaFixture.relativePath,
        length: LegacyMediaFixture.length,
        ownerId: LegacyMediaFixture.ownerId,
      );
      final disk = mediaFile(h, media);
      expect(disk.existsSync(), true);
      expect(await h.coordinator.readMedia(media), png);
      // simulate rollback: backup is unresolved state (pre-retain) in fixture; make primary that unresolved.
      final backup = _backup(h);
      expect(backup.existsSync(), true);
      final backupState = _decode(backup).state;
      final rolled = JournalCodec.encode(
        JournalDocument(
          state: backupState,
          generation: _decode(_primary(h)).generation + 1,
        ),
      );
      _primary(h).writeAsBytesSync(rolled, flush: true);
      await h.restart();
      final discarded = await h.coordinator.discard(id);
      // legacy retained bytes must not be deleted by corrected runtime
      expect(discarded.status, ResolutionStatus.mediaCleanupFailed);
      expect(disk.existsSync(), true);
      expect(disk.readAsBytesSync(), png);
      expect(await h.coordinator.readMedia(media), png);
    });
  });
}
