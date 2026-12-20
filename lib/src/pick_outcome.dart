/// Result of a normal, in-process pick.
///
/// A normal result is distinct from recovery: an empty recovery read is not a
/// cancellation, and a recovered durable file is not an ordinary picker
/// output.
sealed class PickOutcome {
  /// Creates a pick outcome.
  const PickOutcome();
}

/// The picker returned one image.
final class PickCompleted extends PickOutcome {
  /// Creates a completion with one non-empty [path].
  factory PickCompleted({required String path}) {
    if (path.isEmpty) {
      throw ArgumentError('path must not be empty');
    }
    return PickCompleted._(path: path);
  }

  const PickCompleted._({required this.path});

  /// Path returned by the picker for the single image.
  ///
  /// The file is owned by the platform picker cache and is not durable. Copy
  /// it before relying on it. This is distinct from `StoredMedia`, which is
  /// durable recovered media inside the package media root.
  ///
  /// Version 0.1.0 supports one image per pick. A multi-image result must not
  /// be truncated to its first path; it needs a future API.
  final String path;

  @override
  bool operator ==(Object other) =>
      other is PickCompleted && other.path == path;

  @override
  int get hashCode => Object.hash('PickCompleted', path);

  @override
  String toString() => 'PickCompleted';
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
