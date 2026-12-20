import '../candidate.dart';
import '../json_value.dart';
import '../media.dart';
import '../pick_context.dart';
import '../pick_source.dart';

/// Lifecycle of one journaled pick request.
///
/// `expired` is deliberately absent: expiry is derived from [expiresAt] at a
/// caller-supplied clock and must never be frozen into the record.
enum RequestStatus {
  /// Persisted before the picker launched. Blocks a new pick.
  pending,

  /// The application will not wait for the request. Kept as a correlation
  /// barrier so a late payload cannot attach to a newer request.
  abandoned,

  /// The application confirmed an association with this request.
  accepted,

  /// The application rejected the association with this request.
  discarded,
}

/// Lifecycle of one recovered candidate.
enum CandidateResolution {
  /// Not acknowledged yet. Blocks a new pick.
  unresolved,

  /// The application confirmed a request association.
  accepted,

  /// The application rejected the candidate.
  discarded,

  /// The application took ownership of the media without associating it.
  retained,
}

/// One journaled pick request.
///
/// The record keeps the original request context and timestamps. A closed
/// record stays in the journal as a tombstone until retention cleanup is
/// implemented, so an acknowledged request cannot silently reappear.
final class RequestRecord {
  /// Validates and creates a request record.
  factory RequestRecord({
    required String id,
    required PickSource source,
    required PickContext context,
    required DateTime requestedAt,
    required DateTime expiresAt,
    RequestStatus status = RequestStatus.pending,
    DateTime? closedAt,
  }) {
    final String normalizedId = normalizeIdentifier(id, 'id');
    final DateTime requested = requestedAt.toUtc();
    final DateTime expires = expiresAt.toUtc();
    if (!expires.isAfter(requested)) {
      throw ArgumentError('expiresAt must be after requestedAt');
    }
    final DateTime? closed = closedAt?.toUtc();
    if (status == RequestStatus.pending) {
      if (closed != null) {
        throw ArgumentError('a pending request has no close time');
      }
    } else {
      if (closed == null) {
        throw ArgumentError('a closed request requires a close time');
      }
      if (closed.isBefore(requested)) {
        throw ArgumentError('closedAt must not be before requestedAt');
      }
    }
    return RequestRecord._(
      id: normalizedId,
      source: source,
      context: context,
      requestedAt: requested,
      expiresAt: expires,
      status: status,
      closedAt: closed,
    );
  }

  const RequestRecord._({
    required this.id,
    required this.source,
    required this.context,
    required this.requestedAt,
    required this.expiresAt,
    required this.status,
    required this.closedAt,
  });

  /// Package-generated stable request identifier.
  final String id;

  /// Where the pick was launched from.
  final PickSource source;

  /// Application correlation context, normalized by [PickContext].
  final PickContext context;

  /// When the request was created, in UTC.
  final DateTime requestedAt;

  /// When the request expires, in UTC.
  final DateTime expiresAt;

  /// Lifecycle status.
  final RequestStatus status;

  /// When the request was closed, in UTC. Null while [status] is pending.
  final DateTime? closedAt;

  /// Whether the status is terminal for blocking purposes.
  bool get isClosed => status != RequestStatus.pending;

  @override
  bool operator ==(Object other) =>
      other is RequestRecord &&
      other.id == id &&
      other.source == source &&
      other.context == context &&
      other.requestedAt == requestedAt &&
      other.expiresAt == expiresAt &&
      other.status == status &&
      other.closedAt == closedAt;

  @override
  int get hashCode => Object.hash(
    id,
    source,
    context,
    requestedAt,
    expiresAt,
    status,
    closedAt,
  );

  @override
  String toString() =>
      'RequestRecord(id: $id, source: ${source.name}, '
      'status: ${status.name})';
}

/// One recovered upstream payload and its durable acknowledgement state.
///
/// [contexts] are historical snapshots. They stay readable after the
/// referenced request is cleaned up, which is what prevents a late payload
/// from being silently associated with a newer request.
final class CandidateRecord {
  /// Validates and creates a candidate record.
  factory CandidateRecord({
    required String id,
    required DateTime recoveredAt,
    required CandidateOutcome outcome,
    List<CandidateContext> contexts = const <CandidateContext>[],
    StoredMedia? media,
    CopyState? copyState,
    CandidateResolution resolution = CandidateResolution.unresolved,
    DateTime? resolvedAt,
    String? acceptedRequestId,
  }) {
    final String normalizedId = normalizeIdentifier(id, 'id');
    final DateTime recovered = recoveredAt.toUtc();
    final RecoveredCandidate candidate = RecoveredCandidate(
      id: normalizedId,
      recoveredAt: recovered,
      outcome: outcome,
      candidateContexts: contexts,
      media: media,
      copyState: copyState,
    );
    final DateTime? resolved = resolvedAt?.toUtc();
    final String? acceptedId = acceptedRequestId == null
        ? null
        : normalizeIdentifier(acceptedRequestId, 'acceptedRequestId');
    switch (resolution) {
      case CandidateResolution.unresolved:
        if (resolved != null || acceptedId != null) {
          throw ArgumentError(
            'an unresolved candidate has no resolution fields',
          );
        }
      case CandidateResolution.accepted:
        if (resolved == null || acceptedId == null) {
          throw ArgumentError(
            'an accepted candidate requires resolvedAt and acceptedRequestId',
          );
        }
      case CandidateResolution.discarded:
      case CandidateResolution.retained:
        if (resolved == null || acceptedId != null) {
          throw ArgumentError(
            'a ${resolution.name} candidate requires resolvedAt only',
          );
        }
    }
    if (resolved != null && resolved.isBefore(recovered)) {
      throw ArgumentError('resolvedAt must not be before recoveredAt');
    }
    return CandidateRecord._(
      id: normalizedId,
      recoveredAt: recovered,
      outcome: candidate.outcome,
      contexts: candidate.candidateContexts,
      media: candidate.media,
      copyState: candidate.copyState,
      resolution: resolution,
      resolvedAt: resolved,
      acceptedRequestId: acceptedId,
    );
  }

  const CandidateRecord._({
    required this.id,
    required this.recoveredAt,
    required this.outcome,
    required this.contexts,
    required this.media,
    required this.copyState,
    required this.resolution,
    required this.resolvedAt,
    required this.acceptedRequestId,
  });

  /// Package-generated stable candidate identifier.
  final String id;

  /// When the upstream payload was consumed, in UTC.
  final DateTime recoveredAt;

  /// Classification against journaled requests at [recoveredAt].
  final CandidateOutcome outcome;

  /// Historical correlation snapshots. Never a proof of association.
  final List<CandidateContext> contexts;

  /// Durable media identity, only for a complete copy.
  final StoredMedia? media;

  /// Progress of the durable copy.
  final CopyState copyState;

  /// Acknowledgement state.
  final CandidateResolution resolution;

  /// When the candidate was acknowledged, in UTC.
  final DateTime? resolvedAt;

  /// The request confirmed by [CandidateResolution.accepted].
  final String? acceptedRequestId;

  /// Whether the candidate is acknowledged.
  bool get isResolved => resolution != CandidateResolution.unresolved;

  /// Rebuilds the domain view, revalidating every invariant.
  ///
  /// [media] optionally replaces the journal reference, for example with a
  /// reference bound to the owning media store.
  RecoveredCandidate toRecoveredCandidate({StoredMedia? media}) =>
      RecoveredCandidate(
        id: id,
        recoveredAt: recoveredAt,
        outcome: outcome,
        candidateContexts: contexts,
        media: media ?? this.media,
        copyState: copyState,
      );

  @override
  bool operator ==(Object other) =>
      other is CandidateRecord &&
      other.id == id &&
      other.recoveredAt == recoveredAt &&
      other.outcome == outcome &&
      deepEquals(other.contexts, contexts) &&
      other.media == media &&
      other.copyState == copyState &&
      other.resolution == resolution &&
      other.resolvedAt == resolvedAt &&
      other.acceptedRequestId == acceptedRequestId;

  @override
  int get hashCode => Object.hash(
    id,
    recoveredAt,
    outcome,
    deepHash(contexts),
    media,
    copyState,
    resolution,
    resolvedAt,
    acceptedRequestId,
  );

  @override
  String toString() =>
      'CandidateRecord(id: $id, outcome: ${outcome.name}, '
      'copyState: ${copyState.name}, resolution: ${resolution.name})';
}

/// Immutable, validated set of journal records.
///
/// Records are stored in identifier order so the encoded form is
/// deterministic. The state enforces the cross-record invariants that keep one
/// request from becoming two independent live operations and that keep
/// historical contexts consistent with the requests they describe.
final class JournalState {
  /// Validates and creates a journal state.
  factory JournalState({
    Iterable<RequestRecord> requests = const <RequestRecord>[],
    Iterable<CandidateRecord> candidates = const <CandidateRecord>[],
  }) {
    final List<RequestRecord> requestList = requests.toList()
      ..sort((RequestRecord a, RequestRecord b) => a.id.compareTo(b.id));
    final List<CandidateRecord> candidateList = candidates.toList()
      ..sort((CandidateRecord a, CandidateRecord b) => a.id.compareTo(b.id));

    final Map<String, RequestRecord> byRequestId = <String, RequestRecord>{};
    for (final RequestRecord request in requestList) {
      if (byRequestId.containsKey(request.id)) {
        throw ArgumentError('duplicate request id');
      }
      byRequestId[request.id] = request;
    }
    final Map<String, CandidateRecord> byCandidateId =
        <String, CandidateRecord>{};
    for (final CandidateRecord candidate in candidateList) {
      if (byCandidateId.containsKey(candidate.id)) {
        throw ArgumentError('duplicate candidate id');
      }
      byCandidateId[candidate.id] = candidate;
    }

    int pending = 0;
    int unresolved = 0;
    for (final RequestRecord request in requestList) {
      if (request.status == RequestStatus.pending) {
        pending++;
      }
    }
    for (final CandidateRecord candidate in candidateList) {
      if (candidate.resolution == CandidateResolution.unresolved) {
        unresolved++;
      }
    }
    if (pending > 1) {
      throw ArgumentError('at most one request may be pending');
    }
    if (unresolved > 1) {
      throw ArgumentError('at most one candidate may be unresolved');
    }

    final Set<String> mediaPaths = <String>{};
    for (final CandidateRecord candidate in candidateList) {
      // Revalidates the outcome, context and copy invariants.
      candidate.toRecoveredCandidate();
      final StoredMedia? media = candidate.media;
      if (media != null && !mediaPaths.add(media.relativePath)) {
        throw ArgumentError('duplicate media path');
      }
      for (final CandidateContext context in candidate.contexts) {
        final RequestRecord? request = byRequestId[context.requestId];
        if (request == null) {
          continue; // Historical context whose request was cleaned up.
        }
        if (request.context != context.context ||
            request.requestedAt != context.requestedAt ||
            request.expiresAt != context.expiresAt) {
          throw ArgumentError(
            'candidate context contradicts the journaled request',
          );
        }
      }
      final String? acceptedId = candidate.acceptedRequestId;
      if (acceptedId != null) {
        final RequestRecord? request = byRequestId[acceptedId];
        if (request != null && request.status != RequestStatus.accepted) {
          throw ArgumentError(
            'an accepted candidate requires the request to be accepted',
          );
        }
      }
    }

    return JournalState._(
      requests: List<RequestRecord>.unmodifiable(requestList),
      candidates: List<CandidateRecord>.unmodifiable(candidateList),
    );
  }

  const JournalState._({required this.requests, required this.candidates});

  /// An empty state with no records.
  static JournalState empty() => JournalState();

  /// Requests in identifier order.
  final List<RequestRecord> requests;

  /// Candidates in identifier order.
  final List<CandidateRecord> candidates;

  /// Looks up a request by its stable identifier.
  RequestRecord? requestById(String id) {
    for (final RequestRecord request in requests) {
      if (request.id == id) {
        return request;
      }
    }
    return null;
  }

  /// Looks up a candidate by its stable identifier.
  CandidateRecord? candidateById(String id) {
    for (final CandidateRecord candidate in candidates) {
      if (candidate.id == id) {
        return candidate;
      }
    }
    return null;
  }

  /// The request currently blocking a new pick, if any.
  RequestRecord? get pendingRequest {
    for (final RequestRecord request in requests) {
      if (request.status == RequestStatus.pending) {
        return request;
      }
    }
    return null;
  }

  /// The unacknowledged candidate, if any.
  CandidateRecord? get unresolvedCandidate {
    for (final CandidateRecord candidate in candidates) {
      if (candidate.resolution == CandidateResolution.unresolved) {
        return candidate;
      }
    }
    return null;
  }

  /// The unresolved candidate whose only context is [requestId].
  ///
  /// This is the `candidateReady` view of the request. It is derived, never
  /// stored twice, so one outstanding recovery cannot become two independent
  /// live operations.
  CandidateRecord? candidateReadyFor(String requestId) {
    final CandidateRecord? candidate = unresolvedCandidate;
    if (candidate == null ||
        candidate.contexts.length != 1 ||
        candidate.contexts.single.requestId != requestId) {
      return null;
    }
    return candidate;
  }

  /// Returns a copy with the given records appended.
  JournalState withRecords({
    Iterable<RequestRecord> requests = const <RequestRecord>[],
    Iterable<CandidateRecord> candidates = const <CandidateRecord>[],
  }) => JournalState(
    requests: <RequestRecord>[...this.requests, ...requests],
    candidates: <CandidateRecord>[...this.candidates, ...candidates],
  );

  @override
  bool operator ==(Object other) =>
      other is JournalState &&
      deepEquals(other.requests, requests) &&
      deepEquals(other.candidates, candidates);

  @override
  int get hashCode => Object.hash(deepHash(requests), deepHash(candidates));

  @override
  String toString() =>
      'JournalState(requests: ${requests.length}, '
      'candidates: ${candidates.length})';
}
