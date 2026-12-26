import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/src/media/file_media_store.dart';
import 'package:picker_recovery/src/media/media_store.dart';

void main() {
  group('orphan permission record housekeeping', () {
    test('leftover permission after missing image is not reused and fresh copy remains disposable', () async {
      final sandbox = await Directory.systemTemp.createTemp('orphan_permit_');
      addTearDown(() async {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final root = Directory('${sandbox.path}${Platform.pathSeparator}media');
      final source = File('${sandbox.path}${Platform.pathSeparator}source.png');
      await source.writeAsBytes(const <int>[1, 2, 3, 4, 5], flush: true);

      const fixedId = '00112233445566778899aabbccddeeff';
      const freshId = 'ffffffffffffffffffffffffffffffff';
      final ids = <String>[fixedId, fixedId, freshId];
      var idCalls = 0;
      final store = FileMediaStore(
        root,
        objectIdGenerator: () {
          idCalls++;
          return ids.removeAt(0);
        },
      );
      addTearDown(() async => store.close());

      final first = await store.copyFrom(source.path);
      expect(first.relativePath, 'objects/$fixedId.p1.media');

      final imageFile = File(
        '${root.path}${Platform.pathSeparator}objects${Platform.pathSeparator}$fixedId.p1.media',
      );
      final permitFile = File(
        '${root.path}${Platform.pathSeparator}objects${Platform.pathSeparator}$fixedId.p1.right',
      );
      expect(imageFile.existsSync(), isTrue);
      expect(permitFile.existsSync(), isTrue);

      // Model interrupted housekeeping: image removed, permit left behind.
      imageFile.deleteSync();
      expect(imageFile.existsSync(), isFalse);
      expect(permitFile.existsSync(), isTrue);

      final inventory = await store.inventory();
      expect(inventory.committed, isEmpty);
      expect(inventory.isEmpty, isTrue);

      final missing = await store.delete(first);
      expect(missing.outcome, MediaCleanupOutcome.alreadyAbsent);
      // No automatic orphan purge.
      expect(permitFile.existsSync(), isTrue);

      final second = await store.copyFrom(source.path);
      // Collision occurred: fixedId was attempted again and skipped.
      expect(idCalls, greaterThanOrEqualTo(3));
      expect(second.relativePath, 'objects/$freshId.p1.media');
      expect(second.relativePath, isNot(first.relativePath));

      final secondImage = File(
        '${root.path}${Platform.pathSeparator}objects${Platform.pathSeparator}$freshId.p1.media',
      );
      final secondPermit = File(
        '${root.path}${Platform.pathSeparator}objects${Platform.pathSeparator}$freshId.p1.right',
      );
      expect(secondImage.existsSync(), isTrue);
      expect(secondPermit.existsSync(), isTrue);
      // Leftover permit was not reused/overwritten.
      expect(permitFile.existsSync(), isTrue);
      final permitBeforeDelete = permitFile.readAsBytesSync();

      final deleted = await store.delete(second);
      expect(deleted.outcome, MediaCleanupOutcome.deleted);
      expect(secondImage.existsSync(), isFalse);
      // Deleting fresh copy did not affect the unrelated leftover permit.
      expect(permitFile.readAsBytesSync(), permitBeforeDelete);
    });
  });
}
