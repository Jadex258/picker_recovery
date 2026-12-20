import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';

void main() {
  group('PickCompleted', () {
    test('requires at least one path', () {
      expect(() => PickCompleted(paths: <String>[]), throwsArgumentError);
    });

    test('rejects an empty path', () {
      expect(() => PickCompleted(paths: <String>['']), throwsArgumentError);
    });

    test('copies the paths and exposes them read-only', () {
      final List<String> paths = <String>['/cache/a.jpg', '/cache/b.jpg'];
      final PickCompleted completed = PickCompleted(paths: paths);
      paths.clear();
      expect(completed.paths, <String>['/cache/a.jpg', '/cache/b.jpg']);
      expect(() => completed.paths.add('c'), throwsUnsupportedError);
    });

    test('compares by value', () {
      expect(
        PickCompleted(paths: <String>['a']),
        PickCompleted(paths: <String>['a']),
      );
      expect(
        PickCompleted(paths: <String>['a']).hashCode,
        PickCompleted(paths: <String>['a']).hashCode,
      );
      expect(
        PickCompleted(paths: <String>['a']),
        isNot(PickCompleted(paths: <String>['b'])),
      );
      expect(PickCompleted(paths: <String>['a']).toString(), contains('1'));
    });
  });

  group('PickCancelled', () {
    test('is a distinct result from a completion', () {
      const PickOutcome cancelled = PickCancelled();
      expect(cancelled, isA<PickCancelled>());
      expect(cancelled, isNot(isA<PickCompleted>()));
      expect(cancelled, const PickCancelled());
      expect(cancelled.hashCode, const PickCancelled().hashCode);
      expect(cancelled.toString(), 'PickCancelled');
    });
  });

  group('PickFailed', () {
    test('keeps the upstream error available to the caller', () {
      final Exception error = Exception('picker failed');
      expect(PickFailed(error).error, same(error));
      expect(PickFailed(error), PickFailed(error));
      expect(PickFailed(error).hashCode, PickFailed(error).hashCode);
    });

    test('does not include the error text in toString', () {
      const String secret = 'super-secret-token';
      expect(PickFailed(Exception(secret)).toString(), isNot(contains(secret)));
    });
  });

  group('PickOutcome', () {
    test('supports exhaustive switches over the normal results', () {
      String describe(PickOutcome outcome) => switch (outcome) {
        PickCompleted(:final List<String> paths) => 'completed ${paths.length}',
        PickCancelled() => 'cancelled',
        PickFailed() => 'failed',
      };

      expect(describe(PickCompleted(paths: <String>['a'])), 'completed 1');
      expect(describe(const PickCancelled()), 'cancelled');
      expect(describe(PickFailed(Exception('x'))), 'failed');
    });
  });
}
