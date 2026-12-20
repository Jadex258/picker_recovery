import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';

import '../coordinator/picker_adapter.dart';
import '../pick_source.dart';

/// Binds the recovery coordinator to the `image_picker` plugin.
///
/// Only Android implements lost-data retrieval. On every other host the
/// adapter still performs ordinary picks, but [supportsLostDataRecovery] is
/// false and [retrieveLostData] refuses without touching the plugin.
final class ImagePickerAdapter implements PickerAdapter {
  /// Creates an adapter over the installed plugin.
  ///
  /// [picker] and [hostPlatform] are test seams. Production uses the ambient
  /// plugin instance and [defaultTargetPlatform].
  ImagePickerAdapter({ImagePicker? picker, TargetPlatform? hostPlatform})
    : _picker = picker ?? ImagePicker(),
      _hostPlatform = hostPlatform ?? defaultTargetPlatform;

  final ImagePicker _picker;
  final TargetPlatform _hostPlatform;

  @override
  bool get supportsLostDataRecovery => _hostPlatform == TargetPlatform.android;

  @override
  Future<String?> pickImage(PickSource source) async {
    final XFile? file = await _picker.pickImage(
      source: source == PickSource.camera
          ? ImageSource.camera
          : ImageSource.gallery,
    );
    if (file == null) {
      return null;
    }
    if (file.path.isEmpty) {
      // A path is the only thing a normal pick carries. An empty one cannot be
      // exposed as a completion.
      throw StateError('the picker returned an empty path');
    }
    return file.path;
  }

  @override
  Future<LostPickData> retrieveLostData() async {
    if (!supportsLostDataRecovery) {
      throw UnsupportedError('lost data recovery is only available on Android');
    }
    return normalizeLostData(await _picker.retrieveLostData());
  }
}

/// Normalizes one upstream lost-data response.
///
/// Every upstream path is kept. The deprecated single-file accessor is added
/// only when it is not already in the list, so a response that carries both
/// forms is never double counted. A response that reports an error together
/// with files is contradictory: the paths are preserved but the type is
/// downgraded to unknown, so the coordinator records an explicit conflict
/// instead of trusting either half.
LostPickData normalizeLostData(LostDataResponse response) {
  if (response.isEmpty) {
    return LostPickData.empty;
  }
  final List<String> files = <String>[];
  final List<XFile>? upstreamFiles = response.files;
  if (upstreamFiles != null) {
    for (final XFile file in upstreamFiles) {
      final String path = file.path;
      if (path.isNotEmpty && !files.contains(path)) {
        files.add(path);
      }
    }
  }
  final XFile? legacyFile = response.file;
  if (legacyFile != null &&
      legacyFile.path.isNotEmpty &&
      !files.contains(legacyFile.path)) {
    files.add(legacyFile.path);
  }

  final Object? exception = response.exception;
  final LostPickKind kind = _kindOf(response.type);
  final String? errorCode = response.exception?.code;
  final String? errorMessage = response.exception?.message;
  if (files.isEmpty && exception == null) {
    // Not flagged empty upstream, but it has no payload and no error. A type
    // alone cannot be recovered, so preserving the pending request is safer
    // than inventing an error record.
    return LostPickData.empty;
  }
  return LostPickData(
    files: List<String>.unmodifiable(files),
    kind: exception != null && files.isNotEmpty ? LostPickKind.unknown : kind,
    errorCode: errorCode,
    errorMessage: errorMessage,
  );
}

LostPickKind _kindOf(RetrieveType? type) {
  switch (type) {
    case RetrieveType.image:
      return LostPickKind.image;
    case RetrieveType.video:
      return LostPickKind.video;
    case RetrieveType.media:
      return LostPickKind.media;
    case null:
      return LostPickKind.unknown;
  }
}
