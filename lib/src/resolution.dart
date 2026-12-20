import 'media.dart';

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
  ///
  /// [media] is the retained media, or the media preserved because cleanup
  /// failed. It is null when no media is involved.
  const ResolutionResult(this.status, {this.media});

  /// What happened to the record.
  final ResolutionStatus status;

  /// Media owned or preserved by this call.
  final StoredMedia? media;

  @override
  bool operator ==(Object other) =>
      other is ResolutionResult &&
      other.status == status &&
      other.media == media;

  @override
  int get hashCode => Object.hash(status, media);

  @override
  String toString() =>
      'ResolutionResult(${status.name}, hasMedia: ${media != null})';
}
