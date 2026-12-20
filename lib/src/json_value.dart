import 'dart:collection';
import 'dart:convert';

import 'exceptions.dart';

/// Longest accepted identifier, in UTF-16 code units.
const int kMaxIdentifierLength = 256;

/// Largest accepted metadata document, in UTF-8 encoded JSON bytes.
const int kMaxMetadataBytes = 4096;

/// Deepest accepted metadata container nesting. The root map counts as 1.
const int kMaxMetadataDepth = 8;

/// Validates a package identifier without echoing its value in the error.
String normalizeIdentifier(String value, String name) {
  if (value.isEmpty ||
      value.length > kMaxIdentifierLength ||
      !isWellFormedUtf16(value)) {
    throw ArgumentError(
      '$name must be 1-$kMaxIdentifierLength UTF-16 code units of '
      'well-formed text',
    );
  }
  return value;
}

/// Whether [value] contains only paired UTF-16 surrogate sequences.
bool isWellFormedUtf16(String value) {
  for (int i = 0; i < value.length; i++) {
    final int unit = value.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 >= value.length) {
        return false;
      }
      final int next = value.codeUnitAt(i + 1);
      if (next < 0xDC00 || next > 0xDFFF) {
        return false;
      }
      i++;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return false;
    }
  }
  return true;
}

/// Validates bounded JSON metadata and returns a deeply unmodifiable copy.
///
/// Accepted values are `null`, booleans, finite integers and doubles,
/// well-formed strings, lists and maps with string keys. The root map is
/// depth 1. Cycles, unsupported objects and documents above the limits are
/// rejected with [InvalidPickContextException]. No metadata value is echoed
/// in the error.
Map<String, Object?> normalizeMetadata(Map<String, Object?> metadata) {
  final Set<Object> active = HashSet<Object>.identity();
  final Map<String, Object?> normalized = _normalizeMap(
    metadata,
    depth: 1,
    path: r'$',
    active: active,
  );
  final int bytes = utf8.encode(jsonEncode(normalized)).length;
  if (bytes > kMaxMetadataBytes) {
    throw InvalidPickContextException(
      'metadata must encode to at most $kMaxMetadataBytes UTF-8 bytes as '
      'JSON (got $bytes)',
    );
  }
  return normalized;
}

Map<String, Object?> _normalizeMap(
  Map<dynamic, dynamic> map, {
  required int depth,
  required String path,
  required Set<Object> active,
}) {
  _checkDepth(depth, path);
  if (!active.add(map)) {
    throw InvalidPickContextException('metadata contains a cycle at $path');
  }
  final Map<String, Object?> copy = <String, Object?>{};
  map.forEach((Object? key, Object? value) {
    if (key is! String) {
      throw InvalidPickContextException(
        'metadata object keys must be strings at $path',
      );
    }
    if (!isWellFormedUtf16(key)) {
      throw InvalidPickContextException(
        'metadata contains a key that is not well-formed text at $path',
      );
    }
    copy[key] = _normalizeValue(
      value,
      depth: depth,
      path: '$path[${jsonEncode(key)}]',
      active: active,
    );
  });
  active.remove(map);
  return Map<String, Object?>.unmodifiable(copy);
}

List<Object?> _normalizeList(
  List<dynamic> list, {
  required int depth,
  required String path,
  required Set<Object> active,
}) {
  _checkDepth(depth, path);
  if (!active.add(list)) {
    throw InvalidPickContextException('metadata contains a cycle at $path');
  }
  final List<Object?> copy = <Object?>[];
  for (int i = 0; i < list.length; i++) {
    copy.add(
      _normalizeValue(list[i], depth: depth, path: '$path[$i]', active: active),
    );
  }
  active.remove(list);
  return List<Object?>.unmodifiable(copy);
}

Object? _normalizeValue(
  Object? value, {
  required int depth,
  required String path,
  required Set<Object> active,
}) {
  if (value == null || value is bool || value is int) {
    return value;
  }
  if (value is double) {
    if (!value.isFinite) {
      throw InvalidPickContextException(
        'metadata contains a non-finite number at $path',
      );
    }
    return value;
  }
  if (value is String) {
    if (!isWellFormedUtf16(value)) {
      throw InvalidPickContextException(
        'metadata contains text that is not well-formed at $path',
      );
    }
    return value;
  }
  if (value is List) {
    return _normalizeList(value, depth: depth + 1, path: path, active: active);
  }
  if (value is Map) {
    return _normalizeMap(value, depth: depth + 1, path: path, active: active);
  }
  throw InvalidPickContextException(
    'metadata value at $path has unsupported type ${value.runtimeType}',
  );
}

void _checkDepth(int depth, String path) {
  if (depth > kMaxMetadataDepth) {
    throw InvalidPickContextException(
      'metadata exceeds the maximum nesting depth of $kMaxMetadataDepth '
      'at $path',
    );
  }
}

/// Structural equality for normalized JSON values.
bool deepEquals(Object? a, Object? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) {
      return false;
    }
    for (final Object? key in a.keys) {
      if (!b.containsKey(key) || !deepEquals(a[key], b[key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (!deepEquals(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

/// Structural hash for normalized JSON values, consistent with [deepEquals].
int deepHash(Object? value) {
  if (value is Map) {
    int hash = 0;
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      hash ^= Object.hash(entry.key, deepHash(entry.value));
    }
    return Object.hash('map', value.length, hash);
  }
  if (value is List) {
    int hash = 0;
    for (final Object? element in value) {
      hash = 0x1fffffff & (hash * 31 + deepHash(element));
    }
    return Object.hash('list', value.length, hash);
  }
  return value == null ? 0 : value.hashCode;
}
