import 'package:flutter_test/flutter_test.dart';
import 'package:picker_recovery/picker_recovery.dart';
import 'package:picker_recovery/src/journal/journal_exceptions.dart';
import 'package:picker_recovery/src/journal/journal_records.dart';
import 'package:picker_recovery/src/journal/journal_store.dart';

RequestRecord _request() => RequestRecord(
  id: 'request-1',
  source: PickSource.gallery,
  context: PickContext(key: 'draft-1'),
  requestedAt: DateTime.utc(2026, 1, 1),
  expiresAt: DateTime.utc(2026, 1, 2),
);

void main() {
  group('JournalSnapshot', () {
    test('validates health, generation and reason combinations', () {
      expect(
        () => JournalSnapshot(
          state: JournalState.empty(),
          generation: -1,
          health: JournalHealth.fresh,
        ),
        throwsArgumentError,
      );
      expect(
        () => JournalSnapshot(
          state: JournalState.empty(),
          generation: 1,
          health: JournalHealth.fresh,
        ),
        throwsArgumentError,
      );
      expect(
        () => JournalSnapshot(
          state: JournalState(requests: <RequestRecord>[_request()]),
          generation: 0,
          health: JournalHealth.fresh,
        ),
        throwsArgumentError,
      );
      expect(
        () => JournalSnapshot(
          state: JournalState.empty(),
          generation: 0,
          health: JournalHealth.fresh,
          degradedReason: JournalDegradedReason.primaryMissing,
        ),
        throwsArgumentError,
      );
      expect(
        () => JournalSnapshot(
          state: JournalState.empty(),
          generation: 0,
          health: JournalHealth.healthy,
        ),
        throwsArgumentError,
      );
      expect(
        () => JournalSnapshot(
          state: JournalState.empty(),
          generation: 1,
          health: JournalHealth.healthy,
          degradedReason: JournalDegradedReason.primaryInvalid,
        ),
        throwsArgumentError,
      );
      expect(
        () => JournalSnapshot(
          state: JournalState.empty(),
          generation: 0,
          health: JournalHealth.degraded,
          degradedReason: JournalDegradedReason.primaryMissing,
        ),
        throwsArgumentError,
      );
      expect(
        () => JournalSnapshot(
          state: JournalState.empty(),
          generation: 1,
          health: JournalHealth.degraded,
        ),
        throwsArgumentError,
      );
    });

    test('exposes writability for every health', () {
      final JournalSnapshot fresh = JournalSnapshot(
        state: JournalState.empty(),
        generation: 0,
        health: JournalHealth.fresh,
      );
      final JournalSnapshot healthy = JournalSnapshot(
        state: JournalState.empty(),
        generation: 1,
        health: JournalHealth.healthy,
      );
      final JournalSnapshot degraded = JournalSnapshot(
        state: JournalState.empty(),
        generation: 1,
        health: JournalHealth.degraded,
        degradedReason: JournalDegradedReason.primaryInvalid,
      );
      expect(fresh.canWrite, isTrue);
      expect(healthy.canWrite, isTrue);
      expect(degraded.canWrite, isFalse);
      expect(degraded.degradedReason, JournalDegradedReason.primaryInvalid);
    });
  });

  group('JournalException', () {
    test('describes the type and the safe message', () {
      const JournalFormatException error = JournalFormatException(
        'journal is not readable JSON',
      );
      expect(
        error.toString(),
        'JournalFormatException: journal is not readable JSON',
      );
      expect(error.message, 'journal is not readable JSON');
    });
  });
}
