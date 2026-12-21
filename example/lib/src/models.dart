import 'package:picker_recovery/picker_recovery.dart';

/// One fictional expense draft owned by the example host.
final class ExpenseDraft {
  const ExpenseDraft({
    required this.id,
    required this.title,
    required this.amount,
    required this.revision,
  });

  final String id;
  final String title;
  final String amount;
  final int revision;

  static const ExpenseDraft lunch = ExpenseDraft(
    id: 'draft-lunch',
    title: 'Client lunch',
    amount: '48.50',
    revision: 3,
  );

  static const ExpenseDraft taxi = ExpenseDraft(
    id: 'draft-taxi',
    title: 'Taxi to airport',
    amount: '31.20',
    revision: 1,
  );

  static const List<ExpenseDraft> all = <ExpenseDraft>[lunch, taxi];

  static ExpenseDraft? byId(String id) {
    for (final ExpenseDraft draft in all) {
      if (draft.id == id) {
        return draft;
      }
    }
    return null;
  }
}

/// A receipt the host saved in its own storage.
final class AttachmentRecord {
  const AttachmentRecord({
    required this.id,
    required this.draftId,
    required this.relativePath,
    required this.length,
    required this.savedAt,
    required this.source,
    this.candidateId,
    this.requestId,
  });

  factory AttachmentRecord.fromJson(Map<String, Object?> json) {
    return AttachmentRecord(
      id: json['id'] as String,
      draftId: json['draftId'] as String,
      relativePath: json['relativePath'] as String,
      length: json['length'] as int,
      savedAt: DateTime.parse(json['savedAt'] as String),
      source: json['source'] as String,
      candidateId: json['candidateId'] as String?,
      requestId: json['requestId'] as String?,
    );
  }

  final String id;
  final String draftId;
  final String relativePath;
  final int length;
  final DateTime savedAt;

  /// `ephemeral` or `recovered`.
  final String source;
  final String? candidateId;
  final String? requestId;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'draftId': draftId,
    'relativePath': relativePath,
    'length': length,
    'savedAt': savedAt.toIso8601String(),
    'source': source,
    'candidateId': candidateId,
    'requestId': requestId,
  };
}

/// A retained media reference. The full value, including [ownerId], must be
/// persisted or the file cannot be read again.
final class RetainedReference {
  const RetainedReference({
    required this.candidateId,
    required this.relativePath,
    required this.length,
    required this.ownerId,
    required this.retainedAt,
    this.confirmed = true,
  });

  factory RetainedReference.fromMedia(
    String candidateId,
    StoredMedia media, {
    bool confirmed = true,
    DateTime? retainedAt,
  }) {
    return RetainedReference(
      candidateId: candidateId,
      relativePath: media.relativePath,
      length: media.length,
      ownerId: media.ownerId,
      retainedAt: retainedAt ?? DateTime.now().toUtc(),
      confirmed: confirmed,
    );
  }

  factory RetainedReference.fromJson(Map<String, Object?> json) {
    return RetainedReference(
      candidateId: json['candidateId'] as String,
      relativePath: json['relativePath'] as String,
      length: json['length'] as int,
      ownerId: json['ownerId'] as String?,
      retainedAt: DateTime.parse(json['retainedAt'] as String),
      confirmed: json['confirmed'] as bool? ?? true,
    );
  }

  final String candidateId;
  final String relativePath;
  final int length;

  /// May be null only if the caller failed to persist it.
  final String? ownerId;
  final DateTime retainedAt;

  /// False while the package's transfer has not been confirmed by the host.
  /// The reference is still complete and may be readable.
  final bool confirmed;

  StoredMedia toMedia() =>
      StoredMedia(relativePath: relativePath, length: length, ownerId: ownerId);

  bool sameAs(RetainedReference other) =>
      candidateId == other.candidateId &&
      relativePath == other.relativePath &&
      length == other.length &&
      ownerId == other.ownerId;

  RetainedReference copyWith({bool? confirmed}) {
    return RetainedReference(
      candidateId: candidateId,
      relativePath: relativePath,
      length: length,
      ownerId: ownerId,
      retainedAt: retainedAt,
      confirmed: confirmed ?? this.confirmed,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'candidateId': candidateId,
    'relativePath': relativePath,
    'length': length,
    'ownerId': ownerId,
    'retainedAt': retainedAt.toIso8601String(),
    'confirmed': confirmed,
  };
}

/// A recovered receipt whose bytes and metadata are both durable in host
/// storage before the package's destructive `accept`.
///
/// The record is enough to reconcile the saved copy after a restart: it keeps
/// the package candidate, the request the user chose, the target draft and the
/// host installation that made the decision.
final class StagedAttachment {
  const StagedAttachment({
    required this.id,
    required this.candidateId,
    required this.requestId,
    required this.draftId,
    required this.draftRevision,
    required this.installId,
    required this.relativePath,
    required this.length,
    required this.stagedAt,
  });

  factory StagedAttachment.fromRecord(
    AttachmentRecord record, {
    required String candidateId,
    required String requestId,
    required int draftRevision,
    required String installId,
    DateTime? stagedAt,
  }) {
    return StagedAttachment(
      id: record.id,
      candidateId: candidateId,
      requestId: requestId,
      draftId: record.draftId,
      draftRevision: draftRevision,
      installId: installId,
      relativePath: record.relativePath,
      length: record.length,
      stagedAt: stagedAt ?? DateTime.now().toUtc(),
    );
  }

  factory StagedAttachment.fromJson(Map<String, Object?> json) {
    return StagedAttachment(
      id: json['id'] as String,
      candidateId: json['candidateId'] as String,
      requestId: json['requestId'] as String,
      draftId: json['draftId'] as String,
      draftRevision: json['draftRevision'] as int,
      installId: json['installId'] as String,
      relativePath: json['relativePath'] as String,
      length: json['length'] as int,
      stagedAt: DateTime.parse(json['stagedAt'] as String),
    );
  }

  /// Same value as the attachment id that will be written on success.
  final String id;
  final String candidateId;
  final String requestId;
  final String draftId;
  final int draftRevision;
  final String installId;
  final String relativePath;
  final int length;
  final DateTime stagedAt;

  /// A handle for [HostStorage.readAttachment] and delete.
  AttachmentRecord toAttachment() => AttachmentRecord(
    id: id,
    draftId: draftId,
    relativePath: relativePath,
    length: length,
    savedAt: stagedAt,
    source: 'recovered',
    candidateId: candidateId,
    requestId: requestId,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'candidateId': candidateId,
    'requestId': requestId,
    'draftId': draftId,
    'draftRevision': draftRevision,
    'installId': installId,
    'relativePath': relativePath,
    'length': length,
    'stagedAt': stagedAt.toIso8601String(),
  };
}

/// Host-owned state. None of this is written by the package.
final class HostState {
  const HostState({
    required this.installId,
    required this.activeDraftId,
    required this.attachments,
    required this.retained,
    this.staged = const <StagedAttachment>[],
  });

  factory HostState.fresh() {
    return HostState(
      installId: '',
      activeDraftId: ExpenseDraft.lunch.id,
      attachments: const <AttachmentRecord>[],
      retained: const <RetainedReference>[],
    );
  }

  final String installId;
  final String activeDraftId;
  final List<AttachmentRecord> attachments;
  final List<RetainedReference> retained;

  /// Recovered copies saved before a destructive decision, not yet attached.
  final List<StagedAttachment> staged;

  HostState copyWith({
    String? installId,
    String? activeDraftId,
    List<AttachmentRecord>? attachments,
    List<RetainedReference>? retained,
    List<StagedAttachment>? staged,
  }) {
    return HostState(
      installId: installId ?? this.installId,
      activeDraftId: activeDraftId ?? this.activeDraftId,
      attachments: attachments ?? this.attachments,
      retained: retained ?? this.retained,
      staged: staged ?? this.staged,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'installId': installId,
    'activeDraftId': activeDraftId,
    'attachments': attachments
        .map((AttachmentRecord record) => record.toJson())
        .toList(),
    'retained': retained
        .map((RetainedReference reference) => reference.toJson())
        .toList(),
    'staged': staged
        .map((StagedAttachment attachment) => attachment.toJson())
        .toList(),
  };

  factory HostState.fromJson(Map<String, Object?> json) {
    return HostState(
      installId: json['installId'] as String,
      activeDraftId: json['activeDraftId'] as String,
      attachments: (json['attachments'] as List<Object?>)
          .map(
            (Object? value) =>
                AttachmentRecord.fromJson(value! as Map<String, Object?>),
          )
          .toList(),
      retained: (json['retained'] as List<Object?>)
          .map(
            (Object? value) =>
                RetainedReference.fromJson(value! as Map<String, Object?>),
          )
          .toList(),
      staged: (json['staged'] as List<Object?>? ?? const <Object?>[])
          .map(
            (Object? value) =>
                StagedAttachment.fromJson(value! as Map<String, Object?>),
          )
          .toList(),
    );
  }
}
