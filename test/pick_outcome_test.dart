import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';

void main() {
  group('PickCompleted', () {
    test('requires a non-empty path', () {
      expect(() => PickCompleted(path: ''), throwsArgumentError);
    });

    test('carries exactly one image path', () {
      final PickCompleted completed = PickCompleted(path: '/cache/a.jpg');
      expect(completed.path, '/cache/a.jpg');
    });

    test('compares by value', () {
      expect(PickCompleted(path: 'a'), PickCompleted(path: 'a'));
      expect(
        PickCompleted(path: 'a').hashCode,
        PickCompleted(path: 'a').hashCode,
      );
      expect(PickCompleted(path: 'a'), isNot(PickCompleted(path: 'b')));
    });

    test('does not include the path in toString', () {
      const String secret = '/cache/super-secret.jpg';
      expect(PickCompleted(path: secret).toString(), isNot(contains('secret')));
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
        PickCompleted(:final String path) => 'completed $path',
        PickCancelled() => 'cancelled',
        PickFailed() => 'failed',
      };

      expect(describe(PickCompleted(path: 'a')), 'completed a');
      expect(describe(const PickCancelled()), 'cancelled');
      expect(describe(PickFailed(Exception('x'))), 'failed');
    });
  });
}
