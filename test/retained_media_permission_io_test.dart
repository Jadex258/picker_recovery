import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/journal/file_journal_store.dart';
import 'package:picker_recovery/src/journal/journal_codec.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';
import 'package:picker_recovery/src/media/file_media_store.dart';
import 'package:picker_recovery/src/media/media_store.dart';

import 'recovery_coordinator_test.dart'
    show lostImage, mediaFile, pendingRequest;
import 'support/recovery_fakes.dart';

JournalState _readJournal(CoordinatorHarness h) {
  final file = File(
    '${h.journalRoot.path}${Platform.pathSeparator}$kJournalFileName',
  );
  return JournalCodec.decode(file.readAsBytesSync()).state;
}

void main() {
  group('transient permit read I/O', () {
    test('direct delete reports failed (not refused) and retry succeeds', () async {
      final sandbox = await Directory.systemTemp.createTemp('permit_io_');
      addTearDown(() async {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final root = Directory('${sandbox.path}${Platform.pathSeparator}media');
      final source = File('${sandbox.path}${Platform.pathSeparator}src.png');
      await source.writeAsBytes(const <int>[1, 2, 3, 4, 5], flush: true);

      var failPermitRead = false;
      final store = FileMediaStore(
        root,
        beforePermitReadForTest: (_) {
          if (failPermitRead) {
            throw const FileSystemException('injected transient permit read');
          }
        },
      );
      addTearDown(() async => store.close());
      final media = await store.copyFrom(source.path);

      failPermitRead = true;
      final failed = await store.delete(media);
      expect(failed.outcome, MediaCleanupOutcome.failed);
      expect(failed.isComplete, isFalse);
      expect(
        File(
          '${root.path}${Platform.pathSeparator}${media.relativePath.replaceAll('/', Platform.pathSeparator)}',
        ).existsSync(),
        isTrue,
      );

      failPermitRead = false;
      final retried = await store.delete(media);
      expect(retried.outcome, MediaCleanupOutcome.deleted);
      expect(retried.isComplete, isTrue);
    });

    test('coordinator cleanup reports I/O failure separately from refusal and retry succeeds', () async {
      var failPermitRead = false;
      final harness = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12),
        beforePermitReadForTest: (_) {
          if (failPermitRead) {
            throw const FileSystemException('injected transient permit read');
          }
        },
      );
      addTearDown(harness.dispose);

      final request = pendingRequest('req_io_cleanup');
      await harness.coordinator.close();
      await harness.seed(requests: <RequestRecord>[request]);
      await harness.open(
        beforePermitReadForTest: (_) {
          if (failPermitRead) {
            throw const FileSystemException('injected transient permit read');
          }
        },
      );

      final source = await harness.source(
        'image.png',
        bytes: const <int>[9, 8, 7, 6],
      );
      harness.adapter.lostResults.add(lostImage(source.path));
      final recovered = await harness.coordinator.recoverLostData();
      final candidate = recovered.newCandidates.single;
      final media = recovered.outstanding.single.media!;

      // Discard commits the decision but physical cleanup hits transient I/O.
      failPermitRead = true;
      final discard = await harness.coordinator.discard(candidate.id);
      expect(discard.status, ResolutionStatus.mediaCleanupFailed);
      expect(mediaFile(harness, media).existsSync(), isTrue);

      // Expire resolved retention.
      harness.clock.now = DateTime.utc(2026, 12, 30, 12);

      final failedCleanup = await harness.coordinator.cleanup();
      expect(failedCleanup.mediaCleanupFailedCandidateIds, <String>[
        candidate.id,
      ]);
      expect(failedCleanup.mediaCleanupRefusedCandidateIds, isEmpty);
      expect(failedCleanup.removedCandidateIds, isEmpty);
      expect(failedCleanup.removedMediaCount, 0);
      expect(mediaFile(harness, media).existsSync(), isTrue);

      failPermitRead = false;
      final retriedCleanup = await harness.coordinator.cleanup();
      expect(retriedCleanup.mediaCleanupFailedCandidateIds, isEmpty);
      expect(retriedCleanup.mediaCleanupRefusedCandidateIds, isEmpty);
      expect(retriedCleanup.removedCandidateIds, <String>[candidate.id]);
      expect(retriedCleanup.removedMediaCount, 1);
      expect(mediaFile(harness, media).existsSync(), isFalse);
    });

    test('retain protection I/O failure is typed storage error, no commit, retry succeeds', () async {
      var failPermitRead = false;
      final harness = await CoordinatorHarness.create(
        now: DateTime.utc(2026, 12, 20, 12),
        beforePermitReadForTest: (_) {
          if (failPermitRead) {
            throw const FileSystemException('injected transient permit read');
          }
        },
      );
      addTearDown(harness.dispose);

      final request = pendingRequest('req_io_retain');
      await harness.coordinator.close();
      await harness.seed(requests: <RequestRecord>[request]);
      await harness.open(
        beforePermitReadForTest: (_) {
          if (failPermitRead) {
            throw const FileSystemException('injected transient permit read');
          }
        },
      );

      final source = await harness.source(
        'image.png',
        bytes: const <int>[1, 2, 3, 4],
      );
      harness.adapter.lostResults.add(lostImage(source.path));
      final recovered = await harness.coordinator.recoverLostData();
      final candidate = recovered.newCandidates.single;
      final media = recovered.outstanding.single.media!;

      failPermitRead = true;
      await expectLater(
        () => harness.coordinator.retain(candidate.id),
        throwsA(isA<RecoveryStorageException>()),
      );

      // No retain commit happened; candidate remains unresolved.
      final afterFailure = _readJournal(harness);
      final record = afterFailure.candidates.singleWhere(
        (c) => c.id == candidate.id,
      );
      expect(record.resolution, CandidateResolution.unresolved);
      expect(mediaFile(harness, media).existsSync(), isTrue);

      failPermitRead = false;
      final retained = await harness.coordinator.retain(candidate.id);
      expect(retained.status, ResolutionStatus.resolved);
      expect(retained.media, isNotNull);

      // Protected media is not deletable and retry did not remint rights.
      final discard = await harness.coordinator.discard(candidate.id);
      expect(discard.status, ResolutionStatus.alreadyResolved);
      expect(mediaFile(harness, media).existsSync(), isTrue);
    });
  });
}
