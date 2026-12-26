// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/journal/file_journal_store.dart';
import 'package:picker_recovery/src/journal/journal_codec.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';
import 'package:picker_recovery/src/journal/journal_store.dart';

import 'recovery_coordinator_test.dart'
    show pendingRequest, lostImage, mediaFile;
import 'support/recovery_fakes.dart';

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);
String hexDigest(List<int>? bytes) {
  if (bytes == null) return 'absent';
  const chars = '0123456789abcdef';
  final b = StringBuffer();
  for (final v in bytes) {
    b.write(chars[(v >> 4) & 0xf]);
    b.write(chars[v & 0xf]);
  }
  return b.toString();
}

void main() {
  for (final scenario in [
    'healthy',
    'ordinary',
    'repairOnly',
    'replayDiscard',
  ]) {
    test('recovery scenario: $scenario', () async {
      final h = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12, 30),
        initialize: false,
      );
      addTearDown(() async {
        await h.coordinator.close();
      }); // Preserve the entire fixture.
      final key = h.sandbox.uri.pathSegments.reversed.skip(1).first;
      void log(String msg) => print('$scenario $msg');
      log('fixture=$key expected=${hexDigest(png)} clock=${h.clock.now}');
      const request = 'req_replay';
      await h.coordinator.close();
      await h.seed(requests: [pendingRequest(request)]);
      await h.open();
      final primary = File(joinPath(h.journalRoot.path, kJournalFileName));
      final backup = File(joinPath(h.journalRoot.path, kJournalBackupFileName));
      final owner = File(joinPath(h.mediaRoot.path, 'owner.id'));
      JournalDocument decode(File f) =>
          JournalCodec.decode(f.readAsBytesSync());
      log('pending g=${decode(primary).generation}');
      final source = await h.source('single.png', bytes: png);
      h.adapter.lostResults.add(lostImage(source.path));
      final report = await h.coordinator.recoverLostData();
      expect(report.persistenceDegraded, false);
      final first = report.newCandidates.single;
      expect(first.outcome, CandidateOutcome.candidate);
      expect(first.copyState, CopyState.complete);
      final id = first.id;
      final original = report.outstanding.single.media!;
      final ownerId = owner.readAsStringSync();
      expect(original.ownerId, ownerId);
      expect(original.length, png.length);
      final disk = mediaFile(h, original);
      log(
        'request=$request candidate=$id path=${original.relativePath} length=${original.length} ownerId=$ownerId',
      );
      JournalDocument record(File f, CandidateResolution expected) {
        final doc = decode(f);
        final c = doc.state.candidates.single;
        final r = doc.state.requests.single;
        log(
          '${f.uri.pathSegments.last} g=${doc.generation} ${r.id}=${r.status.name} ${c.id}=${c.resolution.name} copy=${c.copyState.name} path=${c.media?.relativePath} length=${c.media?.length} journalLen=${f.readAsBytesSync().length}',
        );
        expect(c.id, id);
        expect(r.id, request);
        expect(c.contexts.single.requestId, request);
        expect(c.copyState, CopyState.complete);
        expect(c.media, original);
        expect(c.resolution, expected);
        return doc;
      }

      final g = record(primary, CandidateResolution.unresolved);
      final gBytes = primary.readAsBytesSync();
      final StoredMedia handle;
      if (scenario == 'ordinary') {
        handle = original;
      } else {
        final result = await h.coordinator.retain(id);
        log('retain=${result.status.name}');
        expect(result.status, ResolutionStatus.resolved);
        handle = result.media!;
      }
      expect(handle, original);
      expect(handle.ownerId, ownerId);
      final saved = File(joinPath(h.sandbox.path, 'caller.json'));
      saved.createSync(exclusive: true);
      saved.writeAsStringSync(
        jsonEncode({
          'relativePath': handle.relativePath,
          'length': handle.length,
          'ownerId': handle.ownerId,
        }),
        flush: true,
      );

      Future<({bool survives, bool gone})> probe(String stage) async {
        List<int>? read;
        String error = 'none';
        try {
          read = await h.coordinator.readMedia(handle);
        } catch (e) {
          error = e.runtimeType.toString();
        }
        final bytes = disk.existsSync() ? disk.readAsBytesSync() : null;
        final inventory = <String, String>{};
        for (final file
            in h.mediaRoot
                .listSync(recursive: true, followLinks: false)
                .whereType<File>()) {
          final data = file.readAsBytesSync();
          inventory[file.path.substring(h.mediaRoot.path.length + 1)] =
              '${data.length} ${hexDigest(data)}';
        }
        log(
          '$stage health=${h.coordinator.journalHealth?.name} exists=${bytes != null} length=${bytes?.length} handleLength=${read?.length} handleEq=${read == null ? false : _bytesEq(read, png)} diskEq=${bytes == null ? false : _bytesEq(bytes, png)} error=$error ownerSame=${owner.readAsStringSync() == ownerId} lostCalls=${h.adapter.lostCalls} inventory=$inventory',
        );
        expect(owner.readAsStringSync(), ownerId);
        expect(h.adapter.lostCalls, 1);
        expect(h.adapter.pickCalls, 0);
        return (
          survives:
              bytes != null &&
              read != null &&
              _bytesEq(bytes, png) &&
              _bytesEq(read, png),
          gone:
              bytes == null &&
              read == null &&
              inventory.length == 1 &&
              inventory.containsKey('owner.id'),
        );
      }

      expect((await probe('before-close')).survives, true);
      await h.coordinator.close();
      final rollback = scenario == 'repairOnly' || scenario == 'replayDiscard';
      if (scenario != 'ordinary') {
        final retained = record(primary, CandidateResolution.retained);
        final prior = record(backup, CandidateResolution.unresolved);
        expect(retained.generation, g.generation + 1);
        expect(prior.generation, g.generation);
        expect(backup.readAsBytesSync(), gBytes);
        expect(disk.readAsBytesSync(), png);
        if (rollback) {
          final vault = rootTemp(h).createTempSync('preserved_');
          final dest = joinPath(vault.path, 'retained.json');
          expect(
            FileSystemEntity.typeSync(dest),
            FileSystemEntityType.notFound,
          );
          final moved = File(primary.path).renameSync(dest);
          log(
            'preserved=${vault.uri.pathSegments.reversed.skip(1).first}/retained.json len=${moved.readAsBytesSync().length}',
          );
          expect(primary.existsSync(), false);
          expect(backup.readAsBytesSync(), gBytes);
          expect(owner.readAsStringSync(), ownerId);
          expect(disk.readAsBytesSync(), png);
        }
      }
      await h.open();
      Future<void> outstanding() async {
        final c = (await h.coordinator.inspect()).outstanding.single;
        expect(c.id, id);
        expect(c.candidateContexts.single.requestId, request);
        expect(c.media, handle);
        expect(c.media!.ownerId, ownerId);
        log('outstanding=${c.id} same request, media and owner');
      }

      if (rollback) {
        expect(h.coordinator.journalHealth, JournalHealth.degraded);
        await outstanding();
        expect((await probe('fallback')).survives, true);
        await expectLater(
          h.coordinator.abandon(request),
          throwsA(isA<RecoveryUnavailableException>()),
        );
        final cleanup = await h.coordinator.cleanup();
        log(
          'abandon refused; cleanup writable=${cleanup.journalWritable} removed=${cleanup.removedCandidateIds}',
        );
        expect(cleanup.journalWritable, false);
        expect(cleanup.removedCandidateIds, isEmpty);
        expect(primary.existsSync(), false);
        expect(backup.readAsBytesSync(), gBytes);
        expect((await probe('after-cleanup')).survives, true);
        await h.coordinator.recoverJournalFromBackup();
        expect(h.coordinator.journalHealth, JournalHealth.healthy);
        record(primary, CandidateResolution.unresolved);
        await outstanding();
        expect((await probe('repaired')).survives, true);
      } else {
        expect(h.coordinator.journalHealth, JournalHealth.healthy);
        if (scenario == 'ordinary') await outstanding();
        expect((await probe('healthy-open')).survives, true);
      }
      ResolutionStatus? status;
      if (scenario != 'repairOnly') {
        status = (await h.coordinator.discard(id)).status;
        log('discard=${status.name}');
      }
      final immediate = await probe('immediate');
      await h.restart();
      final restarted = await probe('restart');
      expect(h.coordinator.journalHealth, JournalHealth.healthy);
      if (scenario == 'repairOnly') {
        await outstanding();
        record(primary, CandidateResolution.unresolved);
      } else if (scenario == 'healthy') {
        expect(status, ResolutionStatus.alreadyResolved);
        record(primary, CandidateResolution.retained);
      } else if (scenario == 'ordinary') {
        expect(status, ResolutionStatus.resolved);
        record(primary, CandidateResolution.discarded);
      } else {
        // Corrected contract: replayed retained media is protected; the discard
        // decision commits but safe deletion is refused.
        expect(status, ResolutionStatus.mediaCleanupFailed);
        record(primary, CandidateResolution.discarded);
      }
      if (scenario == 'ordinary') {
        expect([immediate.gone, restarted.gone], [true, true]);
      } else {
        expect(
          [immediate.survives, restarted.survives],
          [true, true],
          reason: 'Caller-owned file and exact retained handle must both yield the original PNG immediately and after restart.',
        );
      }
    });
  }

  test('replayed accept preserves retained copy (corrected runtime)', () async {
    final h = await CoordinatorHarness.create(
      now: DateTime.utc(2026, 12, 20, 12, 30),
      initialize: false,
    );
    addTearDown(() async {
      await h.coordinator.close();
    });
    const scenario = 'replayAccept';
    void log(String msg) => print('$scenario $msg');
    const request = 'req_replay';
    await h.coordinator.close();
    await h.seed(requests: [pendingRequest(request)]);
    await h.open();
    final primary = File(joinPath(h.journalRoot.path, kJournalFileName));
    final owner = File(joinPath(h.mediaRoot.path, 'owner.id'));
    JournalDocument decode(File f) => JournalCodec.decode(f.readAsBytesSync());
    final source = await h.source('single.png', bytes: png);
    h.adapter.lostResults.add(lostImage(source.path));
    final report = await h.coordinator.recoverLostData();
    final id = report.newCandidates.single.id;
    final original = report.outstanding.single.media!;
    final ownerId = owner.readAsStringSync();
    final disk = mediaFile(h, original);
    expect(ownerId, original.ownerId);
    final result = await h.coordinator.retain(id);
    expect(result.status, ResolutionStatus.resolved);
    final handle = result.media!;
    expect(handle, original);
    await h.coordinator.close();
    final vault = h.sandbox.parent.createTempSync('preserved_');
    final dest = joinPath(vault.path, 'retained.json');
    File(primary.path).renameSync(dest);
    await h.open();
    expect(h.coordinator.journalHealth, JournalHealth.degraded);
    await h.coordinator.recoverJournalFromBackup();
    expect(h.coordinator.journalHealth, JournalHealth.healthy);
    final accepted = await h.coordinator.accept(id, requestId: request);
    log('accept=${accepted.status.name}');
    expect(accepted.status, ResolutionStatus.mediaCleanupFailed);
    List<int>? read;
    try {
      read = await h.coordinator.readMedia(handle);
    } catch (_) {
      read = null;
    }
    final bytes = disk.existsSync() ? disk.readAsBytesSync() : null;
    expect(bytes, png);
    expect(read, png);
    await h.restart();
    final bytes2 = disk.existsSync() ? disk.readAsBytesSync() : null;
    List<int>? read2;
    try {
      read2 = await h.coordinator.readMedia(handle);
    } catch (_) {
      read2 = null;
    }
    expect(bytes2, png);
    expect(read2, png);
    final c = decode(primary).state.candidates.single;
    expect(c.resolution, CandidateResolution.accepted);
    expect(c.media, original);
  });
}

bool _bytesEq(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Directory rootTemp(CoordinatorHarness h) => h.sandbox.parent;
