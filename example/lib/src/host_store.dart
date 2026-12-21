import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'models.dart';

/// Host-owned persistence used by the example controller.
abstract interface class HostStorage {
  Future<HostState> load();

  Future<void> save(HostState state);

  Future<AttachmentRecord> saveAttachment({
    required String draftId,
    required Uint8List bytes,
    required String source,
    String? candidateId,
    String? requestId,
  });

  Future<Uint8List?> readAttachment(AttachmentRecord record);

  Future<void> deleteAttachment(AttachmentRecord record);
}

/// Persistent, host-owned storage for this example.
///
/// It is deliberately separate from the package media root: recovered bytes
/// are copied here before a destructive `accept`.
final class HostStore implements HostStorage {
  factory HostStore(Directory root, {String? installId}) {
    return HostStore._(root, installId);
  }

  HostStore._(this.root, this._installId);

  final Directory root;

  /// Deterministic identity for tests; the app generates one when omitted.
  final String? _installId;

  File get _stateFile =>
      File('${root.path}${Platform.pathSeparator}host_state.json');

  Directory get _attachmentsDir =>
      Directory('${root.path}${Platform.pathSeparator}attachments');

  @override
  Future<HostState> load() async {
    if (!await _stateFile.exists()) {
      final HostState fresh = HostState.fresh().copyWith(
        installId: _installId ?? _randomHex(16),
      );
      await save(fresh);
      return fresh;
    }
    final Map<String, Object?> json =
        jsonDecode(await _stateFile.readAsString()) as Map<String, Object?>;
    return HostState.fromJson(json);
  }

  @override
  Future<void> save(HostState state) async {
    await root.create(recursive: true);
    final File temporary = File('${_stateFile.path}.tmp');
    await temporary.writeAsString(jsonEncode(state.toJson()), flush: true);
    await temporary.rename(_stateFile.path);
  }

  @override
  Future<AttachmentRecord> saveAttachment({
    required String draftId,
    required Uint8List bytes,
    required String source,
    String? candidateId,
    String? requestId,
  }) async {
    final String id =
        '${DateTime.now().toUtc().microsecondsSinceEpoch}-'
        '${_randomHex(4)}';
    final Directory draftDir = Directory(
      '${_attachmentsDir.path}${Platform.pathSeparator}$draftId',
    );
    await draftDir.create(recursive: true);
    final String relativePath = 'attachments/$draftId/$id.img';
    final File target = File(
      '${root.path}${Platform.pathSeparator}'
      '${relativePath.replaceAll('/', Platform.pathSeparator)}',
    );
    final File temporary = File('${target.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(target.path);
    return AttachmentRecord(
      id: id,
      draftId: draftId,
      relativePath: relativePath,
      length: bytes.length,
      savedAt: DateTime.now().toUtc(),
      source: source,
      candidateId: candidateId,
      requestId: requestId,
    );
  }

  @override
  Future<Uint8List?> readAttachment(AttachmentRecord record) async {
    final File file = File(
      '${root.path}${Platform.pathSeparator}'
      '${record.relativePath.replaceAll('/', Platform.pathSeparator)}',
    );
    if (!await file.exists()) {
      return null;
    }
    return file.readAsBytes();
  }

  @override
  Future<void> deleteAttachment(AttachmentRecord record) async {
    final File file = File(
      '${root.path}${Platform.pathSeparator}'
      '${record.relativePath.replaceAll('/', Platform.pathSeparator)}',
    );
    if (await file.exists()) {
      await file.delete();
    }
  }

  String _randomHex(int byteCount) {
    final Random random = Random.secure();
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < byteCount; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}
