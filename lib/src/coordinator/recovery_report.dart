import '../candidate.dart';
import '../pick_context.dart';
import '../pick_source.dart';

/// One journaled request that a lost result may belong to.
final class PendingPick {
  /// Creates an immutable pending view.
  const PendingPick({
    required this.requestId,
    required this.source,
    required this.context,
    required this.requestedAt,
    required this.expiresAt,
  });

  /// Stable request identifier.
  final String requestId;

  /// Camera or gallery.
  final PickSource source;

  /// Application correlation context.
  final PickContext context;

  /// When the request was created, in UTC.
  final DateTime requestedAt;

  /// When the request expires, in UTC.
  final DateTime expiresAt;

  /// Whether the request is expired at [now]. The boundary is inclusive.
  bool isExpiredAt(DateTime now) => !now.toUtc().isBefore(expiresAt);

  @override
  String toString() =>
      'PendingPick(requestId: $requestId, source: ${source.name})';
}

/// Why a recovery call did not perform a destructive upstream read.
enum RecoveryBlock {
  /// Only a backup generation is trustworthy. Writes and reads are unsafe
  /// until the caller explicitly recovers the journal.
  journalDegraded,

  /// The host has no lost-data API.
  platformUnsupported,

  /// An unacknowledged candidate already occupies the single recovery slot.
  outstandingCandidate,
}

/// Result of one explicit recovery call.
final class RecoveryReport {
  /// Creates an immutable report.
  const RecoveryReport({
    required this.upstreamAvailable,
    required this.upstreamEmpty,
    this.upstreamError,
    this.newCandidates = const <RecoveredCandidate>[],
    this.outstanding = const <RecoveredCandidate>[],
    this.pendingPicks = const <PendingPick>[],
    this.expiredRequestIds = const <String>[],
    this.persistenceDegraded = false,
    this.warning,
    this.blocked,
  });

  /// Whether the adapter implements lost-data recovery.
  final bool upstreamAvailable;

  /// Whether this call consumed nothing from upstream.
  final bool upstreamEmpty;

  /// Fixed, sanitized description of an upstream failure.
  final String? upstreamError;

  /// Candidates durably created or attempted by this call.
  final List<RecoveredCandidate> newCandidates;

  /// All unacknowledged candidates, including earlier runs.
  final List<RecoveredCandidate> outstanding;

  /// All pending requests, expired ones included. Expiry is derived.
  final List<PendingPick> pendingPicks;

  /// Ids of pending requests that are expired at the report clock.
  final List<String> expiredRequestIds;

  /// A journal write failed. The state may be less durable than reported.
  final bool persistenceDegraded;

  /// Fixed, sanitized warning. Never contains a path or metadata value.
  final String? warning;

  /// Set when no upstream read was attempted.
  final RecoveryBlock? blocked;

  /// Whether outstanding recovery or request work remains.
  bool get hasUnresolvedWork =>
      outstanding.isNotEmpty || pendingPicks.isNotEmpty;

  @override
  String toString() =>
      'RecoveryReport(upstreamAvailable: $upstreamAvailable, '
      'upstreamEmpty: $upstreamEmpty, newCandidates: ${newCandidates.length}, '
      'outstanding: ${outstanding.length}, '
      'pendingPicks: ${pendingPicks.length}, blocked: ${blocked?.name})';
}
