import 'exceptions.dart';
import 'json_value.dart';

/// Caller-owned correlation context for one pick.
///
/// The package stores this context with a request but never interprets it: it
/// does not know accounts, drafts or field ownership. The application should
/// keep secrets, file paths and personal data out of [metadata].
///
/// The key is opaque to the package. It identifies the draft or field the
/// application intends to fill, for example `draft-42/receipt`.
///
/// Metadata is optional bounded JSON: a string-keyed map of JSON scalars,
/// lists and maps. It is limited to [maxMetadataBytes] UTF-8 bytes when
/// encoded as JSON and to [maxMetadataDepth] container levels, counting the
/// root map as level 1. Non-finite numbers, cycles, values that are not JSON
/// compatible and text that is not well-formed UTF-16 are rejected with
/// [InvalidPickContextException].
///
/// The stored metadata is a deeply unmodifiable defensive copy, so later
/// mutation of the caller's map or of its nested collections cannot change
/// this context.
final class PickContext {
  /// Validates and copies [key] and [metadata].
  factory PickContext({
    required String key,
    Map<String, Object?> metadata = const <String, Object?>{},
  }) {
    if (key.isEmpty || key.length > maxKeyLength || !isWellFormedUtf16(key)) {
      throw InvalidPickContextException(
        'key must be 1-$maxKeyLength UTF-16 code units of well-formed text',
      );
    }
    return PickContext._(key: key, metadata: normalizeMetadata(metadata));
  }

  const PickContext._({required this.key, required this.metadata});

  /// Longest accepted key, in UTF-16 code units.
  static const int maxKeyLength = kMaxIdentifierLength;

  /// Largest accepted metadata document, in UTF-8 encoded JSON bytes.
  static const int maxMetadataBytes = kMaxMetadataBytes;

  /// Deepest accepted metadata nesting. The root map counts as level 1.
  static const int maxMetadataDepth = kMaxMetadataDepth;

  /// Opaque application key, 1-[maxKeyLength] UTF-16 code units.
  final String key;

  /// Deeply unmodifiable, JSON-compatible correlation metadata.
  final Map<String, Object?> metadata;

  @override
  bool operator ==(Object other) =>
      other is PickContext &&
      other.key == key &&
      deepEquals(other.metadata, metadata);

  @override
  int get hashCode => Object.hash(key, deepHash(metadata));

  @override
  String toString() =>
      'PickContext(keyLength: ${key.length}, '
      'metadataEntries: ${metadata.length})';
}
