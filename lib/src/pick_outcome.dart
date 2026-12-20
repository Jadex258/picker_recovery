import 'json_value.dart';

/// Result of a normal, in-process pick.
///
/// A normal result is distinct from recovery: an empty recovery read is not a
/// cancellation, and a recovered durable file is not an ordinary picker
/// output.
sealed class PickOutcome {
  /// Creates a pick outcome.
  const PickOutcome();
}

/// The picker returned one or more files.
final class PickCompleted extends PickOutcome {
  /// Creates a completion with at least one non-empty [paths] entry.
  factory PickCompleted({required List<String> paths}) {
    if (paths.isEmpty) {
      throw ArgumentError(
        'paths must not be empty; use PickCancelled for an empty result',
      );
    }
    for (final String path in paths) {
      if (path.isEmpty) {
        throw ArgumentError('paths must not contain empty entries');
      }
    }
    return PickCompleted._(paths: List<String>.unmodifiable(paths));
  }

  const PickCompleted._({required this.paths});

  /// Paths returned by the picker.
  ///
  /// These files are owned by the platform picker cache and are not durable.
  /// Copy them before relying on them. They are distinct from `StoredMedia`.
  final List<String> paths;

  @override
  bool operator ==(Object other) =>
      other is PickCompleted && deepEquals(other.paths, paths);

  @override
  int get hashCode => Object.hash('PickCompleted', deepHash(paths));

  @override
  String toString() => 'PickCompleted(paths: ${paths.length})';
}

/// The picker returned a normal empty result in a live process.
///
/// This is never inferred from an empty recovery read.
final class PickCancelled extends PickOutcome {
  /// Creates a cancellation.
  const PickCancelled();

  @override
  bool operator ==(Object other) => other is PickCancelled;

  @override
  int get hashCode => (PickCancelled).hashCode;

  @override
  String toString() => 'PickCancelled';
}

/// The picker threw in a live process.
final class PickFailed extends PickOutcome {
  /// Creates a failure that keeps the upstream [error].
  const PickFailed(this.error);

  /// The upstream error, kept for the caller to inspect.
  final Object error;

  @override
  bool operator ==(Object other) => other is PickFailed && other.error == error;

  @override
  int get hashCode => Object.hash('PickFailed', error);

  @override
  String toString() => 'PickFailed';
}
