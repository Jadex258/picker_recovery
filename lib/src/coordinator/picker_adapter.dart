import '../pick_source.dart';

/// What the upstream lost-data payload contained.
///
/// The platform adapter normalizes the plugin types into this shape. Version
/// 0.1.0 only supports a single image, so every other kind is an explicit
/// unsupported upstream state instead of being truncated to an image.
enum LostPickKind {
  /// An image payload.
  image,

  /// A video payload.
  video,

  /// A mixed media payload.
  media,

  /// The upstream type is missing or unrecognized.
  unknown,
}

/// One normalized upstream lost-data payload.
///
/// A successful non-empty read consumes the upstream cache. The coordinator
/// therefore treats this value as the only remaining description of the
/// payload.
final class LostPickData {
  /// Creates a payload description.
  const LostPickData({
    this.files = const <String>[],
    this.kind = LostPickKind.unknown,
    this.errorCode,
    this.errorMessage,
  });

  /// Nothing was lost.
  static const LostPickData empty = LostPickData();

  /// Upstream file paths returned by the plugin cache.
  final List<String> files;

  /// Normalized upstream type.
  final LostPickKind kind;

  /// Upstream error code, if any. Never shown verbatim in a public report.
  final String? errorCode;

  /// Upstream error message, if any. Never shown verbatim in a public report.
  final String? errorMessage;

  /// Whether the read returned nothing at all.
  bool get isEmpty =>
      files.isEmpty && errorCode == null && errorMessage == null;

  @override
  String toString() =>
      'LostPickData(files: ${files.length}, kind: ${kind.name}, '
      'hasError: ${errorCode != null || errorMessage != null})';
}

/// The picker boundary used by the coordinator.
///
/// The production implementation binds `image_picker` in a later review. The
/// coordinator only depends on this interface, so tests use a deterministic
/// fake and never touch a platform channel.
abstract interface class PickerAdapter {
  /// Whether the host platform implements lost-data recovery.
  bool get supportsLostDataRecovery;

  /// Launches one single-image pick.
  ///
  /// Returns the picker path, or null for a normal cancellation. A thrown
  /// error is an upstream failure, not a cancellation.
  Future<String?> pickImage(PickSource source);

  /// Reads and consumes the upstream lost-data payload.
  ///
  /// This is destructive on a non-empty result. An empty result changes
  /// nothing upstream.
  Future<LostPickData> retrieveLostData();
}
