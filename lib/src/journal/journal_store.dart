import 'journal_records.dart';

/// Trustworthiness of a loaded journal generation.
enum JournalHealth {
  /// No journal file exists yet. The state is empty and writable.
  fresh,

  /// The primary generation was loaded and validated.
  healthy,

  /// Only an older backup could be loaded. Writes are refused until the
  /// caller explicitly recovers, because the backup may predate an
  /// acknowledgement and silently replay resolved work.
  degraded,
}

/// Why a journal is [JournalHealth.degraded].
enum JournalDegradedReason {
  /// The primary file is missing but a backup exists.
  primaryMissing,

  /// The primary file exists but could not be read.
  primaryUnreadable,

  /// The primary file was read but is not a valid journal.
  primaryInvalid,
}

/// One loaded journal generation and its trust level.
final class JournalSnapshot {
  /// Validates and creates a snapshot.
  factory JournalSnapshot({
    required JournalState state,
    required int generation,
    required JournalHealth health,
    JournalDegradedReason? degradedReason,
  }) {
    if (generation < 0) {
      throw ArgumentError('generation must not be negative');
    }
    switch (health) {
      case JournalHealth.fresh:
        if (generation != 0 || state != JournalState.empty()) {
          throw ArgumentError('a fresh snapshot is empty at generation 0');
        }
        if (degradedReason != null) {
          throw ArgumentError('a fresh snapshot has no degraded reason');
        }
      case JournalHealth.healthy:
        if (generation < 1) {
          throw ArgumentError('a healthy snapshot has a committed generation');
        }
        if (degradedReason != null) {
          throw ArgumentError('a healthy snapshot has no degraded reason');
        }
      case JournalHealth.degraded:
        if (generation < 1) {
          throw ArgumentError('a degraded snapshot has a committed generation');
        }
        if (degradedReason == null) {
          throw ArgumentError('a degraded snapshot requires a reason');
        }
    }
    return JournalSnapshot._(
      state: state,
      generation: generation,
      health: health,
      degradedReason: degradedReason,
    );
  }

  const JournalSnapshot._({
    required this.state,
    required this.generation,
    required this.health,
    required this.degradedReason,
  });

  /// Validated records of the loaded generation.
  final JournalState state;

  /// Generation number of the loaded document. Zero for a fresh journal.
  final int generation;

  /// Trustworthiness of the loaded generation.
  final JournalHealth health;

  /// Why the generation is degraded, if it is.
  final JournalDegradedReason? degradedReason;

  /// Whether [JournalStore.update] may commit a new generation.
  bool get canWrite => health != JournalHealth.degraded;
}

/// Persistence boundary for the recovery journal.
///
/// Implementations have a single owner per storage root and serialize every
/// operation. A caller must close the store before another one opens the same
/// root.
abstract interface class JournalStore {
  /// Loads the most trustworthy generation.
  Future<JournalSnapshot> load();

  /// Reads the current state, applies [change] and commits the result.
  ///
  /// The change runs under the store lock, so overlapping updates cannot lose
  /// one another. An invalid result or a failed write leaves the previous
  /// generation authoritative.
  Future<JournalSnapshot> update(
    JournalState Function(JournalState current) change,
  );

  /// Explicitly continues from a degraded backup generation.
  ///
  /// A damaged primary is preserved under a package-owned quarantine name.
  /// The caller is responsible for re-checking replayed records before
  /// acknowledging them again.
  Future<JournalSnapshot> recoverFromBackup();

  /// Releases the store. Later operations fail.
  Future<void> close();
}
