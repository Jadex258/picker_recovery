import 'dart:convert';

import '../candidate.dart';
import '../exceptions.dart';
import '../media.dart';
import '../pick_context.dart';
import '../pick_source.dart';
import 'journal_exceptions.dart';
import 'journal_records.dart';

/// One decoded journal generation.
final class JournalDocument {
  /// Creates a document with a committed [generation].
  ///
  /// A committed generation starts at 1. Generation 0 is the in-memory fresh
  /// state and is never written to a file.
  factory JournalDocument({
    required JournalState state,
    required int generation,
  }) {
    if (generation < 1) {
      throw ArgumentError('generation must be at least 1');
    }
    return JournalDocument._(state: state, generation: generation);
  }

  const JournalDocument._({required this.state, required this.generation});

  /// Validated records.
  final JournalState state;

  /// Monotonic generation of this document.
  final int generation;

  @override
  bool operator ==(Object other) =>
      other is JournalDocument &&
      other.state == state &&
      other.generation == generation;

  @override
  int get hashCode => Object.hash(state, generation);

  @override
  String toString() =>
      'JournalDocument(generation: $generation, '
      'requests: ${state.requests.length}, '
      'candidates: ${state.candidates.length})';
}

/// Strict JSON codec for the internal journal format.
///
/// The format is a single JSON object. Unknown fields, unknown enum names,
/// malformed timestamps and inconsistent records are rejected; none of them is
/// ever read as empty state. Error messages never include stored values.
abstract final class JournalCodec {
  /// The only schema version this package writes or reads.
  static const int schemaVersion = 1;

  /// Encodes [document] as canonical UTF-8 JSON.
  static List<int> encode(JournalDocument document) {
    final Map<String, Object?> json = <String, Object?>{
      'schemaVersion': schemaVersion,
      'generation': document.generation,
      'requests': <Object?>[
        for (final RequestRecord request in document.state.requests)
          _encodeRequest(request),
      ],
      'candidates': <Object?>[
        for (final CandidateRecord candidate in document.state.candidates)
          _encodeCandidate(candidate),
      ],
    };
    return utf8.encode(jsonEncode(json));
  }

  /// Decodes and validates [bytes].
  ///
  /// Throws [UnsupportedJournalVersionException] for any version other than
  /// [schemaVersion], and [JournalFormatException] for malformed or
  /// inconsistent content.
  static JournalDocument decode(List<int> bytes) {
    final Object? raw;
    try {
      raw = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const JournalFormatException('journal is not readable JSON');
    }
    final Map<String, Object?> json = _object(raw, 'journal');
    // The version discriminator is checked before any version-specific shape.
    // A future document may add or rename fields, and it must be classified as
    // unsupported rather than corrupt so it is never repaired or overwritten.
    final int version = _integer(json['schemaVersion'], 'schemaVersion');
    if (version != schemaVersion) {
      throw UnsupportedJournalVersionException(
        foundVersion: version,
        supportedVersion: schemaVersion,
      );
    }
    _exactKeys(json, const <String>{
      'schemaVersion',
      'generation',
      'requests',
      'candidates',
    }, 'journal');

    final int generation = _integer(json['generation'], 'generation');
    if (generation < 1) {
      throw const JournalFormatException('generation must be at least 1');
    }

    final List<Object?> requestJson = _list(json['requests'], 'requests');
    final List<Object?> candidateJson = _list(json['candidates'], 'candidates');
    final List<RequestRecord> requests = <RequestRecord>[
      for (final Object? entry in requestJson) _decodeRequest(entry),
    ];
    final List<CandidateRecord> candidates = <CandidateRecord>[
      for (final Object? entry in candidateJson) _decodeCandidate(entry),
    ];

    final JournalState state;
    try {
      state = JournalState(requests: requests, candidates: candidates);
    } on ArgumentError {
      throw const JournalFormatException('journal records are inconsistent');
    }
    return JournalDocument(state: state, generation: generation);
  }
}

Map<String, Object?> _encodeRequest(RequestRecord request) => <String, Object?>{
  'id': request.id,
  'source': request.source.name,
  'context': _encodeContext(request.context),
  'requestedAt': _encodeTime(request.requestedAt),
  'expiresAt': _encodeTime(request.expiresAt),
  'status': request.status.name,
  'closedAt': _encodeTimeOrNull(request.closedAt),
};

Map<String, Object?> _encodeCandidate(CandidateRecord candidate) =>
    <String, Object?>{
      'id': candidate.id,
      'recoveredAt': _encodeTime(candidate.recoveredAt),
      'outcome': candidate.outcome.name,
      'contexts': <Object?>[
        for (final CandidateContext context in candidate.contexts)
          _encodeCandidateContext(context),
      ],
      'copyState': candidate.copyState.name,
      'media': candidate.media == null ? null : _encodeMedia(candidate.media!),
      'resolution': candidate.resolution.name,
      'resolvedAt': _encodeTimeOrNull(candidate.resolvedAt),
      'acceptedRequestId': candidate.acceptedRequestId,
    };

Map<String, Object?> _encodeCandidateContext(CandidateContext context) =>
    <String, Object?>{
      'requestId': context.requestId,
      'context': _encodeContext(context.context),
      'requestedAt': _encodeTime(context.requestedAt),
      'expiresAt': _encodeTime(context.expiresAt),
    };

Map<String, Object?> _encodeContext(PickContext context) => <String, Object?>{
  'key': context.key,
  'metadata': context.metadata,
};

Map<String, Object?> _encodeMedia(StoredMedia media) => <String, Object?>{
  'relativePath': media.relativePath,
  'length': media.length,
};

String _encodeTime(DateTime time) => time.toUtc().toIso8601String();

String? _encodeTimeOrNull(DateTime? time) =>
    time == null ? null : _encodeTime(time);

RequestRecord _decodeRequest(Object? raw) {
  final Map<String, Object?> json = _object(raw, 'request');
  _exactKeys(json, const <String>{
    'id',
    'source',
    'context',
    'requestedAt',
    'expiresAt',
    'status',
    'closedAt',
  }, 'request');
  try {
    return RequestRecord(
      id: _string(json['id'], 'request.id'),
      source: _enumValue(PickSource.values, json['source'], 'request.source'),
      context: _decodeContext(json['context']),
      requestedAt: _time(json['requestedAt'], 'request.requestedAt'),
      expiresAt: _time(json['expiresAt'], 'request.expiresAt'),
      status: _enumValue(
        RequestStatus.values,
        json['status'],
        'request.status',
      ),
      closedAt: _timeOrNull(json['closedAt'], 'request.closedAt'),
    );
  } on ArgumentError {
    throw const JournalFormatException('request record is malformed');
  }
}

CandidateRecord _decodeCandidate(Object? raw) {
  final Map<String, Object?> json = _object(raw, 'candidate');
  _exactKeys(json, const <String>{
    'id',
    'recoveredAt',
    'outcome',
    'contexts',
    'copyState',
    'media',
    'resolution',
    'resolvedAt',
    'acceptedRequestId',
  }, 'candidate');
  final List<Object?> contextJson = _list(
    json['contexts'],
    'candidate.contexts',
  );
  try {
    return CandidateRecord(
      id: _string(json['id'], 'candidate.id'),
      recoveredAt: _time(json['recoveredAt'], 'candidate.recoveredAt'),
      outcome: _enumValue(
        CandidateOutcome.values,
        json['outcome'],
        'candidate.outcome',
      ),
      contexts: <CandidateContext>[
        for (final Object? context in contextJson)
          _decodeCandidateContext(context),
      ],
      copyState: _enumValue(
        CopyState.values,
        json['copyState'],
        'candidate.copyState',
      ),
      media: _decodeMediaOrNull(json['media']),
      resolution: _enumValue(
        CandidateResolution.values,
        json['resolution'],
        'candidate.resolution',
      ),
      resolvedAt: _timeOrNull(json['resolvedAt'], 'candidate.resolvedAt'),
      acceptedRequestId: _stringOrNull(
        json['acceptedRequestId'],
        'candidate.acceptedRequestId',
      ),
    );
  } on ArgumentError {
    throw const JournalFormatException('candidate record is malformed');
  }
}

CandidateContext _decodeCandidateContext(Object? raw) {
  final Map<String, Object?> json = _object(raw, 'candidate.context');
  _exactKeys(json, const <String>{
    'requestId',
    'context',
    'requestedAt',
    'expiresAt',
  }, 'candidate.context');
  try {
    return CandidateContext(
      requestId: _string(json['requestId'], 'candidate.context.requestId'),
      context: _decodeContext(json['context']),
      requestedAt: _time(json['requestedAt'], 'candidate.context.requestedAt'),
      expiresAt: _time(json['expiresAt'], 'candidate.context.expiresAt'),
    );
  } on ArgumentError {
    throw const JournalFormatException('candidate context is malformed');
  }
}

PickContext _decodeContext(Object? raw) {
  final Map<String, Object?> json = _object(raw, 'context');
  _exactKeys(json, const <String>{'key', 'metadata'}, 'context');
  final Map<String, Object?> metadata = _object(
    json['metadata'],
    'context.metadata',
  );
  try {
    return PickContext(
      key: _string(json['key'], 'context.key'),
      metadata: metadata,
    );
  } on ArgumentError {
    throw const JournalFormatException('context is malformed');
  } on PickerRecoveryException {
    throw const JournalFormatException('context is malformed');
  }
}

StoredMedia? _decodeMediaOrNull(Object? raw) {
  if (raw == null) {
    return null;
  }
  final Map<String, Object?> json = _object(raw, 'media');
  _exactKeys(json, const <String>{'relativePath', 'length'}, 'media');
  try {
    return StoredMedia(
      relativePath: _string(json['relativePath'], 'media.relativePath'),
      length: _integer(json['length'], 'media.length'),
    );
  } on ArgumentError {
    throw const JournalFormatException('media record is malformed');
  }
}

Map<String, Object?> _object(Object? value, String name) {
  if (value is! Map<String, Object?>) {
    throw JournalFormatException('$name must be a JSON object');
  }
  return value;
}

List<Object?> _list(Object? value, String name) {
  if (value is! List<Object?>) {
    throw JournalFormatException('$name must be a JSON array');
  }
  return value;
}

String _string(Object? value, String name) {
  if (value is! String) {
    throw JournalFormatException('$name must be a string');
  }
  return value;
}

String? _stringOrNull(Object? value, String name) =>
    value == null ? null : _string(value, name);

int _integer(Object? value, String name) {
  if (value is! int) {
    throw JournalFormatException('$name must be an integer');
  }
  return value;
}

DateTime _time(Object? value, String name) {
  if (value is! String) {
    throw JournalFormatException('$name must be a timestamp string');
  }
  final DateTime? parsed = DateTime.tryParse(value);
  if (parsed == null || !parsed.isUtc) {
    throw JournalFormatException('$name must be a UTC timestamp');
  }
  return parsed;
}

DateTime? _timeOrNull(Object? value, String name) =>
    value == null ? null : _time(value, name);

T _enumValue<T extends Enum>(List<T> values, Object? value, String name) {
  if (value is! String) {
    throw JournalFormatException('$name must be a string');
  }
  for (final T candidate in values) {
    if (candidate.name == value) {
      return candidate;
    }
  }
  throw JournalFormatException('$name has an unknown value');
}

void _exactKeys(Map<String, Object?> json, Set<String> expected, String name) {
  if (json.length != expected.length || !json.keys.every(expected.contains)) {
    throw JournalFormatException('$name has an unexpected field set');
  }
}
