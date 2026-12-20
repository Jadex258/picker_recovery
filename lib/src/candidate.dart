import 'json_value.dart';
import 'media.dart';
import 'pick_context.dart';

/// How one recovered upstream payload relates to journaled requests.
///
/// The upstream picker API exposes no request id, timestamp or draft id, so
/// none of these outcomes proves that a file belongs to a request. Only
/// [candidate] names one plausible request, and the application must still
/// confirm it with the user.
enum CandidateOutcome {
  /// Exactly one compatible unresolved request is unexpired, and no older
  /// compatible request exists. The association is a candidate, not a match.
  candidate,

  /// Two or more compatible requests exist, or an older compatible request
  /// exists. No single context is chosen.
  ambiguous,

  /// No compatible unresolved request exists.
  orphaned,

  /// Compatible requests exist but all are expired at classification time.
  expired,

  /// Requests exist but their kind conflicts with the recovered payload.
  conflicting,

  /// An upstream error produced no file. This is an error record only.
  unknown,
}

/// Progress of the durable copy of recovered media.
enum CopyState {
  /// No upstream media exists, for example for an upstream error record.
  none,

  /// Upstream media was consumed but the durable copy is not complete.
  pending,

  /// The durable copy finished. [RecoveredCandidate.media] is available.
  complete,

  /// The durable copy failed. The application may retry while the upstream
  /// source paths still exist.
  failed,
}

/// The correlation context of one request that a recovered payload might
/// belong to.
///
/// A context carries no proof. The application must check the current account,
/// the draft and the field ownership before it shows or associates recovered
/// content, and it must ask the user before confirming an association.
final class CandidateContext {
  /// Validates and creates a candidate context.
  factory CandidateContext({
    required String requestId,
    required PickContext context,
    required DateTime requestedAt,
    required DateTime expiresAt,
  }) {
    final String id = normalizeIdentifier(requestId, 'requestId');
    final DateTime requested = requestedAt.toUtc();
    final DateTime expires = expiresAt.toUtc();
    if (!expires.isAfter(requested)) {
      throw ArgumentError('expiresAt must be after requestedAt');
    }
    return CandidateContext._(
      requestId: id,
      context: context,
      requestedAt: requested,
      expiresAt: expires,
    );
  }

  const CandidateContext._({
    required this.requestId,
    required this.context,
    required this.requestedAt,
    required this.expiresAt,
  });

  /// Identifier of the journaled request this context describes.
  final String requestId;

  /// The application context supplied when the request was created.
  final PickContext context;

  /// When the request was created, in UTC.
  final DateTime requestedAt;

  /// When the request expires, in UTC.
  final DateTime expiresAt;

  /// The application-defined context key.
  String get contextKey => context.key;

  /// The application-supplied correlation metadata.
  Map<String, Object?> get metadata => context.metadata;

  /// How long the request had existed at [now], clamped to zero if the clock
  /// is before [requestedAt].
  Duration ageAt(DateTime now) {
    final Duration age = now.toUtc().difference(requestedAt);
    return age.isNegative ? Duration.zero : age;
  }

  /// Whether the request is expired at [now].
  ///
  /// The boundary is inclusive: the request is expired when `now` equals
  /// [expiresAt].
  bool isExpiredAt(DateTime now) => !now.toUtc().isBefore(expiresAt);

  @override
  bool operator ==(Object other) =>
      other is CandidateContext &&
      other.requestId == requestId &&
      other.context == context &&
      other.requestedAt == requestedAt &&
      other.expiresAt == expiresAt;

  @override
  int get hashCode => Object.hash(requestId, context, requestedAt, expiresAt);

  @override
  String toString() =>
      'CandidateContext(requestId: $requestId, '
      'contextKeyLength: ${context.key.length}, '
      'requestedAt: ${requestedAt.toIso8601String()}, '
      'expiresAt: ${expiresAt.toIso8601String()})';
}

/// One consumed upstream payload and the contexts it might belong to.
///
/// [media] is the durable copy and is exposed only when [copyState] is
/// [CopyState.complete]. It is never a path owned by the picker cache.
final class RecoveredCandidate {
  /// Validates and creates a recovered candidate.
  ///
  /// The outcome restricts the context list, classified at [recoveredAt]:
  ///
  /// - [CandidateOutcome.candidate] requires exactly one context that is
  ///   unexpired.
  /// - [CandidateOutcome.ambiguous] requires at least two distinct contexts
  ///   and at least one that is unexpired.
  /// - [CandidateOutcome.expired] requires at least one context, all expired.
  /// - [CandidateOutcome.orphaned], [CandidateOutcome.conflicting] and
  ///   [CandidateOutcome.unknown] require no contexts.
  ///
  /// Expiry is inclusive at `expiresAt` and is evaluated only against
  /// [recoveredAt], never the current wall clock, so a historical record keeps
  /// its classification after a later restart. Request ids in the context list
  /// must be distinct. [media] is allowed only with [CopyState.complete], and
  /// [CopyState.complete] requires [media]. An [CandidateOutcome.unknown]
  /// record has no upstream media and therefore uses [CopyState.none].
  factory RecoveredCandidate({
    required String id,
    required DateTime recoveredAt,
    required CandidateOutcome outcome,
    List<CandidateContext> candidateContexts = const <CandidateContext>[],
    StoredMedia? media,
    CopyState? copyState,
  }) {
    final String normalizedId = normalizeIdentifier(id, 'id');
    final DateTime recovered = recoveredAt.toUtc();
    final List<CandidateContext> contexts = List<CandidateContext>.unmodifiable(
      candidateContexts,
    );
    final CopyState copy =
        copyState ??
        (outcome == CandidateOutcome.unknown
            ? CopyState.none
            : CopyState.pending);

    _validateOutcome(outcome, contexts, recovered);
    _validateDistinctRequests(contexts);
    _validateCopy(outcome, copy, media);

    return RecoveredCandidate._(
      id: normalizedId,
      recoveredAt: recovered,
      outcome: outcome,
      candidateContexts: contexts,
      media: media,
      copyState: copy,
    );
  }

  const RecoveredCandidate._({
    required this.id,
    required this.recoveredAt,
    required this.outcome,
    required this.candidateContexts,
    required this.media,
    required this.copyState,
  });

  /// Package-generated candidate identifier.
  final String id;

  /// When the upstream payload was consumed, in UTC.
  ///
  /// This is the immutable classification instant for expiry checks.
  final DateTime recoveredAt;

  /// Classification of the payload against journaled requests.
  final CandidateOutcome outcome;

  /// Contexts that might belong to this payload. Never a proof.
  final List<CandidateContext> candidateContexts;

  /// Durable media identity, present only for a complete copy.
  final StoredMedia? media;

  /// Progress of the durable media copy.
  final CopyState copyState;

  @override
  bool operator ==(Object other) =>
      other is RecoveredCandidate &&
      other.id == id &&
      other.recoveredAt == recoveredAt &&
      other.outcome == outcome &&
      deepEquals(other.candidateContexts, candidateContexts) &&
      other.media == media &&
      other.copyState == copyState;

  @override
  int get hashCode => Object.hash(
    id,
    recoveredAt,
    outcome,
    deepHash(candidateContexts),
    media,
    copyState,
  );

  @override
  String toString() =>
      'RecoveredCandidate(id: $id, outcome: ${outcome.name}, '
      'candidateContexts: ${candidateContexts.length}, '
      'copyState: ${copyState.name}, hasMedia: ${media != null})';
}

void _validateOutcome(
  CandidateOutcome outcome,
  List<CandidateContext> contexts,
  DateTime recoveredAt,
) {
  final int count = contexts.length;
  switch (outcome) {
    case CandidateOutcome.candidate:
      if (count != 1) {
        throw ArgumentError(
          'a candidate outcome requires exactly one candidate context',
        );
      }
      if (contexts.single.isExpiredAt(recoveredAt)) {
        throw ArgumentError(
          'a candidate outcome requires a context that is unexpired at '
          'recoveredAt',
        );
      }
    case CandidateOutcome.ambiguous:
      if (count < 2) {
        throw ArgumentError(
          'an ambiguous outcome requires at least two candidate contexts',
        );
      }
      if (contexts.every(
        (CandidateContext context) => context.isExpiredAt(recoveredAt),
      )) {
        throw ArgumentError(
          'an ambiguous outcome requires at least one context that is '
          'unexpired at recoveredAt',
        );
      }
    case CandidateOutcome.expired:
      if (count < 1) {
        throw ArgumentError(
          'an expired outcome requires at least one candidate context',
        );
      }
      if (contexts.any(
        (CandidateContext context) => !context.isExpiredAt(recoveredAt),
      )) {
        throw ArgumentError(
          'an expired outcome requires every context to be expired at '
          'recoveredAt',
        );
      }
    case CandidateOutcome.orphaned:
    case CandidateOutcome.conflicting:
    case CandidateOutcome.unknown:
      if (count != 0) {
        throw ArgumentError(
          'a ${outcome.name} outcome cannot carry candidate contexts',
        );
      }
  }
}

void _validateDistinctRequests(List<CandidateContext> contexts) {
  final Set<String> requestIds = <String>{};
  for (final CandidateContext context in contexts) {
    if (!requestIds.add(context.requestId)) {
      throw ArgumentError('candidate contexts must have distinct request ids');
    }
  }
}

void _validateCopy(
  CandidateOutcome outcome,
  CopyState copyState,
  StoredMedia? media,
) {
  if (copyState == CopyState.complete) {
    if (media == null) {
      throw ArgumentError('media is required when copyState is complete');
    }
  } else if (media != null) {
    throw ArgumentError('media is only exposed when copyState is complete');
  }

  if (outcome == CandidateOutcome.unknown) {
    if (copyState != CopyState.none) {
      throw ArgumentError('an unknown outcome has no upstream media to copy');
    }
  } else if (copyState == CopyState.none) {
    throw ArgumentError('copyState none is only valid for an unknown outcome');
  }
}
