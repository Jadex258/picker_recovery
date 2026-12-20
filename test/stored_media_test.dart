import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';

void main() {
  group('StoredMedia', () {
    test('accepts a relative path and a length', () {
      final StoredMedia media = StoredMedia(
        relativePath: 'candidates/one.jpg',
        length: 123,
      );
      expect(media.relativePath, 'candidates/one.jpg');
      expect(media.length, 123);
    });

    test('accepts an empty file', () {
      expect(
        () => StoredMedia(relativePath: 'candidates/empty.jpg', length: 0),
        returnsNormally,
      );
    });

    test('rejects an empty path', () {
      expect(
        () => StoredMedia(relativePath: '', length: 1),
        throwsArgumentError,
      );
    });

    test('rejects an absolute or escaping path', () {
      for (final String path in <String>[
        '/absolute/one.jpg',
        'C:/absolute/one.jpg',
        r'C:\absolute\one.jpg',
        r'candidates\one.jpg',
        '../one.jpg',
        'candidates/../../one.jpg',
        'candidates//one.jpg',
        'candidates/./one.jpg',
        'candidates/one.jpg/',
      ]) {
        expect(
          () => StoredMedia(relativePath: path, length: 1),
          throwsArgumentError,
          reason: '$path must be rejected',
        );
      }
    });

    test('rejects a negative length', () {
      expect(
        () => StoredMedia(relativePath: 'candidates/one.jpg', length: -1),
        throwsArgumentError,
      );
    });

    test('compares by value', () {
      expect(
        StoredMedia(relativePath: 'a.jpg', length: 1),
        StoredMedia(relativePath: 'a.jpg', length: 1),
      );
      expect(
        StoredMedia(relativePath: 'a.jpg', length: 1).hashCode,
        StoredMedia(relativePath: 'a.jpg', length: 1).hashCode,
      );
      expect(
        StoredMedia(relativePath: 'a.jpg', length: 1),
        isNot(StoredMedia(relativePath: 'b.jpg', length: 1)),
      );
    });

    test('does not include the path in toString', () {
      final StoredMedia media = StoredMedia(
        relativePath: 'candidates/secret.jpg',
        length: 1,
      );
      expect(media.toString(), isNot(contains('secret')));
    });
  });
}
