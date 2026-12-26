import 'media.dart';

/// Outcome of accepting, discarding or retaining a candidate.
enum ResolutionStatus {
  /// The resolution was persisted.
  resolved,

  /// The record was already resolved; the call changed nothing.
  alreadyResolved,

  /// No record has that identifier.
  notFound,

  /// The candidate has no usable durable copy.
  ///
  /// The copy is incomplete, failed, unsupported or no longer readable, so
  /// accepting or retaining it would report a recovery that carries no media.
  /// Nothing was persisted. Discard the candidate, or recover again if the
  /// upstream source still exists.
  mediaUnavailable,

  /// The record was resolved, but owned media could not be deleted or safe
  /// deletion could not be established.
  mediaCleanupFailed,
}

/// Idempotent result of a resolution call.
final class ResolutionResult {
  /// Creates a result for [status].
  ///
  /// [media] is the retained media, or the media preserved because cleanup
  /// failed or was withheld. It is null when no media is involved.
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
