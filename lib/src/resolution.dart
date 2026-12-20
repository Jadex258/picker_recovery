/// Outcome of accepting, discarding or retaining a candidate.
enum ResolutionStatus {
  /// The resolution was persisted.
  resolved,

  /// The record was already resolved; the call changed nothing.
  alreadyResolved,

  /// No record has that identifier.
  notFound,

  /// The record was resolved, but owned media could not be deleted.
  mediaCleanupFailed,
}

/// Idempotent result of a resolution call.
final class ResolutionResult {
  /// Creates a result for [status].
  const ResolutionResult(this.status);

  /// What happened to the record.
  final ResolutionStatus status;

  @override
  bool operator ==(Object other) =>
      other is ResolutionResult && other.status == status;

  @override
  int get hashCode => status.hashCode;

  @override
  String toString() => 'ResolutionResult(${status.name})';
}
