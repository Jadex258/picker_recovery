import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';

void main() {
  group('ResolutionResult', () {
    test('carries every documented status', () {
      for (final ResolutionStatus status in ResolutionStatus.values) {
        expect(ResolutionResult(status).status, status);
      }
    });

    test('compares by value', () {
      expect(
        const ResolutionResult(ResolutionStatus.resolved),
        const ResolutionResult(ResolutionStatus.resolved),
      );
      expect(
        const ResolutionResult(ResolutionStatus.resolved),
        isNot(const ResolutionResult(ResolutionStatus.notFound)),
      );
      expect(
        const ResolutionResult(ResolutionStatus.resolved).hashCode,
        const ResolutionResult(ResolutionStatus.resolved).hashCode,
      );
      expect(
        const ResolutionResult(ResolutionStatus.notFound).toString(),
        contains('notFound'),
      );
    });
  });
}
