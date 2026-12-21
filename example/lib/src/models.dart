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
  });

  factory RetainedReference.fromMedia(String candidateId, StoredMedia media) {
    return RetainedReference(
      candidateId: candidateId,
      relativePath: media.relativePath,
      length: media.length,
      ownerId: media.ownerId,
      retainedAt: DateTime.now().toUtc(),
    );
  }

  factory RetainedReference.fromJson(Map<String, Object?> json) {
    return RetainedReference(
      candidateId: json['candidateId'] as String,
      relativePath: json['relativePath'] as String,
      length: json['length'] as int,
      ownerId: json['ownerId'] as String?,
      retainedAt: DateTime.parse(json['retainedAt'] as String),
    );
  }

  final String candidateId;
  final String relativePath;
  final int length;

  /// May be null only if the caller failed to persist it.
  final String? ownerId;
  final DateTime retainedAt;

  StoredMedia toMedia() =>
      StoredMedia(relativePath: relativePath, length: length, ownerId: ownerId);

  Map<String, Object?> toJson() => <String, Object?>{
    'candidateId': candidateId,
    'relativePath': relativePath,
    'length': length,
    'ownerId': ownerId,
    'retainedAt': retainedAt.toIso8601String(),
  };
}

/// Host-owned state. None of this is written by the package.
final class HostState {
  const HostState({
    required this.installId,
    required this.activeDraftId,
    required this.attachments,
    required this.retained,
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

  HostState copyWith({
    String? installId,
    String? activeDraftId,
    List<AttachmentRecord>? attachments,
    List<RetainedReference>? retained,
  }) {
    return HostState(
      installId: installId ?? this.installId,
      activeDraftId: activeDraftId ?? this.activeDraftId,
      attachments: attachments ?? this.attachments,
      retained: retained ?? this.retained,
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
    );
  }
}
