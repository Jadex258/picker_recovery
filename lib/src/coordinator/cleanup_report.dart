import '../media.dart';

/// Result of one explicit cleanup pass.
///
/// Nothing is repaired automatically. Missing media and incomplete copies are
/// reported so the application can reconcile them.
final class CleanupReport {
  /// Creates an immutable report.
  const CleanupReport({
    this.journalWritable = true,
    this.removedRequestIds = const <String>[],
    this.removedCandidateIds = const <String>[],
    this.removedMediaCount = 0,
    this.unreferencedMedia = const <StoredMedia>[],
    this.missingMediaCandidateIds = const <String>[],
    this.incompleteCopyCandidateIds = const <String>[],
    this.incompleteMediaEntries = 0,
    this.mediaCleanupFailedCandidateIds = const <String>[],
    this.mediaCleanupRefusedCandidateIds = const <String>[],
    this.errors = const <String>[],
  });

  /// Whether the journal was healthy enough for destructive work.
  final bool journalWritable;

  /// Closed request tombstones removed by this pass.
  final List<String> removedRequestIds;

  /// Resolved candidate tombstones removed by this pass.
  final List<String> removedCandidateIds;

  /// Package-owned media files deleted by this pass.
  final int removedMediaCount;

  /// Committed media that no journal record references.
  ///
  /// These may be the only copy of a lost file. They are always reported and
  /// never deleted by cleanup; the caller reconciles them explicitly.
  final List<StoredMedia> unreferencedMedia;

  /// Outstanding candidates whose journaled media reference is missing.
  final List<String> missingMediaCandidateIds;

  /// Outstanding candidates whose copy is incomplete and has no media.
  final List<String> incompleteCopyCandidateIds;

  /// Temporary files or empty reservations under the media root.
  final int incompleteMediaEntries;

  /// Resolved candidates whose owned media deletion failed.
  final List<String> mediaCleanupFailedCandidateIds;

  /// Resolved candidates whose owned media was refused as untrusted.
  ///
  /// A refused reference is not retried blindly: the file was not verified as
  /// package-owned.
  final List<String> mediaCleanupRefusedCandidateIds;

  /// Fixed, sanitized failures encountered during the pass.
  final List<String> errors;

  @override
  String toString() =>
      'CleanupReport(journalWritable: $journalWritable, '
      'removedRequestIds: ${removedRequestIds.length}, '
      'removedCandidateIds: ${removedCandidateIds.length}, '
      'removedMediaCount: $removedMediaCount, '
      'unreferencedMedia: ${unreferencedMedia.length}, '
      'errors: ${errors.length})';
}
