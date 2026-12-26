import 'dart:typed_data';

import '../media.dart';

/// Outcome of an explicit media cleanup request.
///
/// Missing, refused and failed cleanup are separate so a caller never treats
/// an unverified path as deleted.
enum MediaCleanupOutcome {
  /// A verified package-owned file was deleted.
  deleted,

  /// No file exists at the reference. The operation is already complete.
  alreadyAbsent,

  /// The reference was not a verified package-owned file, so nothing changed.
  refused,

  /// The file is package-owned but the delete operation failed.
  failed,
}

/// Result of [MediaStore.delete].
final class MediaCleanupResult {
  /// Creates a cleanup result.
  const MediaCleanupResult(this.outcome);

  /// What happened to the referenced file.
  final MediaCleanupOutcome outcome;

  /// Whether a file was deleted by this call.
  bool get isDeleted => outcome == MediaCleanupOutcome.deleted;

  /// Whether no further cleanup is required for this reference.
  ///
  /// A refused reference is deliberately not complete: the caller must
  /// reconcile it instead of retrying the same delete.
  bool get isComplete =>
      outcome == MediaCleanupOutcome.deleted ||
      outcome == MediaCleanupOutcome.alreadyAbsent;

  @override
  bool operator ==(Object other) =>
      other is MediaCleanupResult && other.outcome == outcome;

  @override
  int get hashCode => outcome.hashCode;

  @override
  String toString() => 'MediaCleanupResult(${outcome.name})';
}

/// Read-only view of the files under one media root.
///
/// Nothing is deleted or repaired by taking an inventory. A committed file may
/// still be unreferenced by the journal; the coordinator must reconcile it
/// before any cleanup.
final class MediaInventory {
  /// Creates an inventory.
  MediaInventory({
    required Iterable<StoredMedia> committed,
    required this.incomplete,
  }) : committed = List<StoredMedia>.unmodifiable(committed);

  /// Complete, package-owned files in relative-path order.
  final List<StoredMedia> committed;

  /// Temporary files, empty reservations or package-named entries that are
  /// not a complete regular file.
  final int incomplete;

  /// Whether no package-owned entry exists.
  bool get isEmpty => committed.isEmpty && incomplete == 0;

  @override
  String toString() =>
      'MediaInventory(committed: ${committed.length}, '
      'incomplete: $incomplete)';
}

/// Storage boundary for recovered media.
///
/// The journal root and the media root are supplied separately. One store
/// instance owns one media root and serializes its operations. Cross-process
/// and cross-isolate ownership is a caller requirement; this layer has no lock
/// file.
///
/// A [StoredMedia] value is a reference, not an authorization to delete. A
/// cleanup caller must have persisted its resolution first and must have
/// excluded retained and outstanding candidates. The store verifies the file
/// layout, confinement, type and length before it deletes anything.
abstract interface class MediaStore {
  /// Streams one source file into the private media root.
  ///
  /// The source is opened read-only and is never moved, overwritten or
  /// deleted. The copy is written to a temporary file in bounded chunks,
  /// flushed, checked against the byte count and only then renamed into a
  /// collision-safe committed name.
  ///
  /// [expectedLength] is an optional caller-known length. When supplied, a
  /// source whose length differs is rejected before and during the copy.
  ///
  /// Throws a [MediaException] subtype on failure. No partially written file
  /// is ever returned as [StoredMedia].
  ///
  /// A retry needs the source path to still exist. The picker cache is
  /// ephemeral and this layer cannot recover source bytes that were lost.
  Future<StoredMedia> copyFrom(String sourcePath, {int? expectedLength});

  /// Explicitly deletes one verified package-owned file.
  ///
  /// The operation is idempotent for a missing file. It never deletes a
  /// directory, a symbolic link, an unrelated file or a file whose actual
  /// length differs from [media].
  Future<MediaCleanupResult> delete(StoredMedia media);

  /// Revokes deletion authority for one verified package-owned file.
  ///
  /// A new-layout object becomes permanently protected before retain commits.
  /// Legacy-layout objects have no permit and need no write.
  Future<void> protect(StoredMedia media);

  /// Whether [media] names a verified package-owned file.
  ///
  /// Returns false when the file is missing. Throws [MediaReferenceException]
  /// when the reference is not owned by this store.
  Future<bool> exists(StoredMedia media);

  /// Whether [media] is a verified package-owned file that can actually be
  /// read.
  ///
  /// This is stronger than [exists]: it opens the file and reads a bounded
  /// probe, so a correct-length file with denied read access is not accepted.
  /// It never allocates the whole file. A missing or unreadable file returns
  /// false; an untrusted reference throws [MediaReferenceException].
  Future<bool> canRead(StoredMedia media);

  /// Reads the bytes of one verified package-owned file.
  ///
  /// The reference is validated exactly like [exists]: it must name a regular
  /// file inside this store's layout, reached without leaving the media root,
  /// with the recorded length. It must also carry this store's [ownershipId].
  /// A missing file, a symbolic link, an unrelated reference or a length
  /// mismatch throws [MediaReferenceException].
  Future<Uint8List> read(StoredMedia media);

  /// Durable identity of this media root.
  ///
  /// It is stored in the root and survives reconstruction of the store. It is
  /// an identity, not a secret: a reference that carries it is bound to this
  /// root, but the value does not authenticate who created the reference.
  Future<String> ownershipId();

  /// Lists committed and incomplete entries without changing them.
  Future<MediaInventory> inventory();

  /// Releases the store. Later operations fail with a [StateError].
  Future<void> close();
}
