import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/journal/file_journal_store.dart';
import 'package:picker_recovery/src/journal/journal_codec.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';
import 'package:picker_recovery/src/journal/journal_store.dart';

import 'recovery_coordinator_test.dart'
    show lostImage, mediaFile, pendingRequest;
import 'support/recovery_fakes.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

JournalDocument _decode(File f) => JournalCodec.decode(f.readAsBytesSync());
File _primary(Directory root) =>
    File('${root.path}${Platform.pathSeparator}$kJournalFileName');

Map<String, Object?> _readPermit(CoordinatorHarness h, StoredMedia media) {
  final name = media.relativePath.split('/').last;
  const suffix = '.p1.media';
  final id = name.substring(0, name.length - suffix.length);
  final permit = File(
    '${h.mediaRoot.path}${Platform.pathSeparator}objects${Platform.pathSeparator}$id.p1.right',
  );
  return jsonDecode(permit.readAsStringSync()) as Map<String, Object?>;
}

void main() {
  group('interrupted retain preserves protected bytes', () {
    for (final phase in <JournalWritePhase>[
      JournalWritePhase.beforeTempWrite,
      JournalWritePhase.beforePrimaryReplace,
      JournalWritePhase.afterPrimaryReplace,
    ]) {
      test(
        'retain interrupted at ${phase.name} does not restore deletion rights',
        () async {
          final h = await CoordinatorHarness.create(
            now: DateTime.utc(2026, 12, 20, 12, 30),
          );
          addTearDown(() async {
            try {
              await h.coordinator.close();
            } catch (_) {}
            if (h.sandbox.existsSync()) {
              h.sandbox.deleteSync(recursive: true);
            }
          });

          const request = 'req_retain_interrupt';
          await h.coordinator.close();
          await h.seed(requests: <RequestRecord>[pendingRequest(request)]);
          await h.open();

          final source = await h.source('single.png', bytes: _png);
          h.adapter.lostResults.add(lostImage(source.path));
          final report = await h.coordinator.recoverLostData();
          expect(report.persistenceDegraded, isFalse);
          final original = report.outstanding.single.media!;
          final id = report.newCandidates.single.id;
          expect(original.relativePath, endsWith('.p1.media'));
          expect(_readPermit(h, original)['state'], 'deletable');

          final primary = _primary(h.journalRoot);
          final genBefore = _decode(primary).generation;

          var armed = true;
          var hookFired = false;
          String? permitStateAtFault;
          int? primaryGenAtFault;

          await h.restart(
            journalFaults: (JournalWritePhase p) {
              if (!armed || p != phase) return;
              hookFired = true;
              permitStateAtFault = _readPermit(h, original)['state'] as String?;
              primaryGenAtFault = _decode(primary).generation;
              throw const FileSystemException('injected retain fault');
            },
          );

          Object? error;
          try {
            await h.coordinator.retain(id);
          } catch (e) {
            error = e;
          }
          armed = false;

          expect(
            hookFired,
            isTrue,
            reason: 'fault hook must fire during retain',
          );
          expect(error, isNotNull, reason: 'retain must not confirm on fault');
          expect(
            permitStateAtFault,
            'protected',
            reason: 'permit must be protected before journal fault',
          );

          final primaryAfter = _decode(primary);
          if (phase == JournalWritePhase.afterPrimaryReplace) {
            expect(
              primaryAfter.state.candidates.single.resolution,
              CandidateResolution.retained,
            );
          } else {
            expect(primaryGenAtFault, genBefore);
            expect(
              primaryAfter.state.candidates.single.resolution,
              CandidateResolution.unresolved,
            );
          }

          // Restart without fault.
          await h.restart();

          // Bytes and permit survive restart.
          expect(await h.coordinator.readMedia(original), _png);
          expect(_readPermit(h, original)['state'], 'protected');

          if (h.coordinator.journalHealth == JournalHealth.degraded) {
            await h.coordinator.recoverJournalFromBackup();
          }
          expect(h.coordinator.journalHealth, JournalHealth.healthy);

          // Retry retain: resolves or is already resolved depending on commit point.
          final retried = await h.coordinator.retain(id);
          if (phase == JournalWritePhase.afterPrimaryReplace) {
            expect(retried.status, ResolutionStatus.alreadyResolved);
            // alreadyResolved is not proof of what the prior attempt decided.
          } else {
            expect(retried.status, ResolutionStatus.resolved);
            expect(retried.media, original);
          }
          expect(_readPermit(h, original)['state'], 'protected');

          // Discard after retained state must not delete protected bytes.
          final discard = await h.coordinator.discard(id);
          expect(discard.status, ResolutionStatus.alreadyResolved);
          expect(mediaFile(h, original).existsSync(), isTrue);
          expect(await h.coordinator.readMedia(original), _png);
          expect(_readPermit(h, original)['state'], 'protected');

          final cleanup = await h.coordinator.cleanup();
          expect(cleanup.removedCandidateIds, isEmpty);
          expect(mediaFile(h, original).existsSync(), isTrue);
          expect(await h.coordinator.readMedia(original), _png);
          expect(_readPermit(h, original)['state'], 'protected');
        },
      );
    }

    test('discard immediately after restart before retrying retain keeps protected bytes', () async {
      final h = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12, 30),
      );
      addTearDown(() async {
        try {
          await h.coordinator.close();
        } catch (_) {}
        if (h.sandbox.existsSync()) {
          h.sandbox.deleteSync(recursive: true);
        }
      });

      const request = 'req_retain_discard';
      await h.coordinator.close();
      await h.seed(requests: <RequestRecord>[pendingRequest(request)]);
      await h.open();

      final source = await h.source('single.png', bytes: _png);
      h.adapter.lostResults.add(lostImage(source.path));
      final report = await h.coordinator.recoverLostData();
      final original = report.outstanding.single.media!;
      final id = report.newCandidates.single.id;

      var armed = true;
      await h.restart(
        journalFaults: (JournalWritePhase p) {
          if (!armed || p != JournalWritePhase.beforeTempWrite) return;
          armed = false;
          throw const FileSystemException('injected retain fault');
        },
      );

      await expectLater(
        () => h.coordinator.retain(id),
        throwsA(isA<RecoveryPersistenceException>()),
      );

      await h.restart();
      if (h.coordinator.journalHealth == JournalHealth.degraded) {
        await h.coordinator.recoverJournalFromBackup();
      }

      // Discard immediately (no retain retry). Permit was already protected.
      final discard = await h.coordinator.discard(id);
      // Decision may commit but physical deletion must not remove protected bytes.
      expect(
        discard.status,
        anyOf(ResolutionStatus.resolved, ResolutionStatus.mediaCleanupFailed),
      );
      expect(mediaFile(h, original).existsSync(), isTrue);
      expect(await h.coordinator.readMedia(original), _png);
      expect(_readPermit(h, original)['state'], 'protected');

      final cleanup = await h.coordinator.cleanup();
      expect(cleanup.removedCandidateIds, isEmpty);
      expect(mediaFile(h, original).existsSync(), isTrue);
      expect(await h.coordinator.readMedia(original), _png);
    });
  });
}
