/// Base type for failures reported by `picker_recovery`.
///
/// The message is written to be safe to log: it describes the violated rule
/// and never echoes application metadata, file paths or upstream errors.
abstract class PickerRecoveryException implements Exception {
  /// Creates an exception with a safe, descriptive [message].
  const PickerRecoveryException(this.message);

  /// Human-readable description of the failure.
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// A [PickContext] key or metadata document violates the documented bounds.
final class InvalidPickContextException extends PickerRecoveryException {
  /// Creates an exception with a safe, descriptive [message].
  const InvalidPickContextException(super.message);
}
