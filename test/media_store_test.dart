import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/media/media_exceptions.dart';
import 'package:picker_recovery/src/media/media_store.dart';

void main() {
  group('MediaException', () {
    test('describes the rule without a path', () {
      const MediaSourceMissingException exception =
          MediaSourceMissingException();

      expect(exception.message, 'media source does not exist');
      expect(
        exception.toString(),
        'MediaSourceMissingException: media source does not exist',
      );
    });
  });

  group('MediaCleanupResult', () {
    test('reports each outcome', () {
      const MediaCleanupResult deleted = MediaCleanupResult(
        MediaCleanupOutcome.deleted,
      );
      const MediaCleanupResult absent = MediaCleanupResult(
        MediaCleanupOutcome.alreadyAbsent,
      );
      const MediaCleanupResult refused = MediaCleanupResult(
        MediaCleanupOutcome.refused,
      );
      const MediaCleanupResult failed = MediaCleanupResult(
        MediaCleanupOutcome.failed,
      );

      expect(deleted.isDeleted, isTrue);
      expect(deleted.isComplete, isTrue);
      expect(absent.isDeleted, isFalse);
      expect(absent.isComplete, isTrue);
      expect(refused.isDeleted, isFalse);
      expect(refused.isComplete, isFalse);
      expect(failed.isDeleted, isFalse);
      expect(failed.isComplete, isFalse);
    });

    test('compares by value and prints only the outcome', () {
      const MediaCleanupResult result = MediaCleanupResult(
        MediaCleanupOutcome.deleted,
      );
      expect(result, const MediaCleanupResult(MediaCleanupOutcome.deleted));
      expect(
        result.hashCode,
        const MediaCleanupResult(MediaCleanupOutcome.deleted).hashCode,
      );
      expect(
        result,
        isNot(const MediaCleanupResult(MediaCleanupOutcome.refused)),
      );
      expect(result.toString(), 'MediaCleanupResult(deleted)');
    });
  });

  group('MediaInventory', () {
    test('is empty only without committed or incomplete entries', () {
      final MediaInventory empty = MediaInventory(
        committed: const <StoredMedia>[],
        incomplete: 0,
      );
      expect(empty.isEmpty, isTrue);
      expect(empty.toString(), 'MediaInventory(committed: 0, incomplete: 0)');

      final MediaInventory incomplete = MediaInventory(
        committed: const <StoredMedia>[],
        incomplete: 1,
      );
      expect(incomplete.isEmpty, isFalse);
    });

    test('keeps a read-only copy of committed entries', () {
      final List<StoredMedia> source = <StoredMedia>[
        StoredMedia(relativePath: 'objects/one.media', length: 1),
      ];
      final MediaInventory inventory = MediaInventory(
        committed: source,
        incomplete: 0,
      );
      source.clear();

      expect(inventory.committed, hasLength(1));
      expect(
        () => inventory.committed.add(
          StoredMedia(relativePath: 'objects/two.media', length: 1),
        ),
        throwsUnsupportedError,
      );
    });
  });
}
