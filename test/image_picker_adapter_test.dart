import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:picker_recovery/src/adapter/image_picker_adapter.dart';
import 'package:picker_recovery/src/coordinator/picker_adapter.dart';
import 'package:picker_recovery/src/pick_source.dart';

/// Deterministic stand-in for the Android plugin implementation.
///
/// It extends the platform interface so the real `ImagePicker` facade, and
/// therefore the real adapter, runs unchanged above it.
final class FakeImagePickerPlatform extends ImagePickerPlatform {
  XFile? pickResult;
  Object? pickError;
  LostDataResponse lostResult = LostDataResponse.empty();
  Object? lostError;
  int pickCalls = 0;
  int lostCalls = 0;
  ImageSource? lastSource;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    pickCalls++;
    lastSource = source;
    final Object? error = pickError;
    if (error != null) {
      throw error;
    }
    return pickResult;
  }

  @override
  Future<LostDataResponse> getLostData() async {
    lostCalls++;
    final Object? error = lostError;
    if (error != null) {
      throw error;
    }
    return lostResult;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ImagePickerPlatform original;
  late FakeImagePickerPlatform fake;

  setUp(() {
    original = ImagePickerPlatform.instance;
    fake = FakeImagePickerPlatform();
    ImagePickerPlatform.instance = fake;
  });

  tearDown(() {
    ImagePickerPlatform.instance = original;
  });

  group('normal picks', () {
    test('maps camera and gallery to the plugin sources', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.pickResult = XFile('/cache/photo.jpg');

      expect(await adapter.pickImage(PickSource.camera), '/cache/photo.jpg');
      expect(fake.lastSource, ImageSource.camera);
      expect(fake.pickCalls, 1);

      expect(await adapter.pickImage(PickSource.gallery), '/cache/photo.jpg');
      expect(fake.lastSource, ImageSource.gallery);
      expect(fake.pickCalls, 2);
    });

    test('a null result is a normal cancellation', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );

      expect(await adapter.pickImage(PickSource.gallery), isNull);
      expect(fake.pickCalls, 1);
    });

    test('a picker error is rethrown unchanged', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      final PlatformException error = PlatformException(code: 'denied');
      fake.pickError = error;

      await expectLater(
        adapter.pickImage(PickSource.camera),
        throwsA(same(error)),
      );
      expect(fake.pickCalls, 1);
    });

    test('an empty path is not exposed as a completion', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.pickResult = XFile('');

      await expectLater(
        adapter.pickImage(PickSource.gallery),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('lost data normalization', () {
    test('an empty response carries nothing', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );

      final LostPickData data = await adapter.retrieveLostData();

      expect(data.isEmpty, isTrue);
      expect(data.files, isEmpty);
      expect(data.kind, LostPickKind.unknown);
      expect(fake.lostCalls, 1);
    });

    test('a single image keeps one path and the image type', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.lostResult = LostDataResponse(
        file: XFile('/cache/one.jpg'),
        files: <XFile>[XFile('/cache/one.jpg')],
        type: RetrieveType.image,
      );

      final LostPickData data = await adapter.retrieveLostData();

      expect(data.files, <String>['/cache/one.jpg']);
      expect(data.kind, LostPickKind.image);
      expect(data.errorCode, isNull);
      expect(data.isEmpty, isFalse);
      expect(fake.lostCalls, 1);
    });

    test(
      'the legacy single-file accessor is used when files is null',
      () async {
        final ImagePickerAdapter adapter = ImagePickerAdapter(
          hostPlatform: TargetPlatform.android,
        );
        fake.lostResult = LostDataResponse(
          file: XFile('/legacy/one.jpg'),
          type: RetrieveType.image,
        );

        final LostPickData data = await adapter.retrieveLostData();

        expect(data.files, <String>['/legacy/one.jpg']);
      },
    );

    test('the legacy accessor is never double counted', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.lostResult = LostDataResponse(
        file: XFile('/cache/b.jpg'),
        files: <XFile>[XFile('/cache/a.jpg'), XFile('/cache/b.jpg')],
        type: RetrieveType.image,
      );

      final LostPickData data = await adapter.retrieveLostData();

      expect(data.files, <String>['/cache/a.jpg', '/cache/b.jpg']);
    });

    test('a contradictory legacy path is preserved, not dropped', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.lostResult = LostDataResponse(
        file: XFile('/cache/other.jpg'),
        files: <XFile>[XFile('/cache/a.jpg')],
        type: RetrieveType.image,
      );

      final LostPickData data = await adapter.retrieveLostData();

      expect(data.files, <String>['/cache/a.jpg', '/cache/other.jpg']);
    });

    test('multiple files are all preserved in order', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.lostResult = LostDataResponse(
        file: XFile('/cache/c.jpg'),
        files: <XFile>[
          XFile('/cache/a.jpg'),
          XFile('/cache/b.jpg'),
          XFile('/cache/c.jpg'),
        ],
        type: RetrieveType.image,
      );

      final LostPickData data = await adapter.retrieveLostData();

      expect(data.files, <String>[
        '/cache/a.jpg',
        '/cache/b.jpg',
        '/cache/c.jpg',
      ]);
    });

    test('empty path entries are ignored', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.lostResult = LostDataResponse(
        files: <XFile>[XFile(''), XFile('/cache/a.jpg')],
        type: RetrieveType.image,
      );

      final LostPickData data = await adapter.retrieveLostData();

      expect(data.files, <String>['/cache/a.jpg']);
    });

    test('an error-only payload keeps its type and error fields', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.lostResult = LostDataResponse(
        exception: PlatformException(code: 'camera_error', message: 'raw'),
        type: RetrieveType.image,
      );

      final LostPickData data = await adapter.retrieveLostData();

      expect(data.files, isEmpty);
      expect(data.kind, LostPickKind.image);
      expect(data.errorCode, 'camera_error');
      expect(data.errorMessage, 'raw');
      expect(data.isEmpty, isFalse);
    });

    test('an error together with files downgrades the type', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.lostResult = LostDataResponse(
        file: XFile('/cache/one.jpg'),
        files: <XFile>[XFile('/cache/one.jpg')],
        exception: PlatformException(code: 'partial'),
        type: RetrieveType.image,
      );

      final LostPickData data = await adapter.retrieveLostData();

      expect(data.files, <String>['/cache/one.jpg']);
      expect(data.kind, LostPickKind.unknown);
      expect(data.errorCode, 'partial');
    });

    test('video, media and missing types keep their own kind', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );

      fake.lostResult = LostDataResponse(
        files: <XFile>[XFile('/cache/v.mp4')],
        type: RetrieveType.video,
      );
      expect((await adapter.retrieveLostData()).kind, LostPickKind.video);

      fake.lostResult = LostDataResponse(
        files: <XFile>[XFile('/cache/m.bin')],
        type: RetrieveType.media,
      );
      expect((await adapter.retrieveLostData()).kind, LostPickKind.media);

      fake.lostResult = LostDataResponse(files: <XFile>[XFile('/cache/u')]);
      expect((await adapter.retrieveLostData()).kind, LostPickKind.unknown);
      expect(fake.lostCalls, 3);
    });

    test('a response with no payload at all is empty', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.lostResult = LostDataResponse();

      final LostPickData data = await adapter.retrieveLostData();

      expect(data.isEmpty, isTrue);
    });

    test('a type without a file has nothing to recover', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.lostResult = LostDataResponse(type: RetrieveType.image);

      final LostPickData data = await adapter.retrieveLostData();

      expect(data.files, isEmpty);
      expect(data.isEmpty, isTrue);
    });

    test('an upstream read error propagates to the coordinator', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.android,
      );
      fake.lostError = PlatformException(code: 'read_failed');

      await expectLater(
        adapter.retrieveLostData(),
        throwsA(isA<PlatformException>()),
      );
      expect(fake.lostCalls, 1);
    });

    test('describes a payload without paths or upstream text', () {
      const LostPickData data = LostPickData(
        files: <String>['/private/cache/photo.jpg'],
        kind: LostPickKind.image,
        errorCode: 'code',
        errorMessage: 'upstream detail',
      );

      final String description = data.toString();

      expect(description, contains('files: 1'));
      expect(description, isNot(contains('/private')));
      expect(description, isNot(contains('upstream detail')));
    });
  });

  group('unsupported hosts', () {
    test('refuses recovery without calling the plugin', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.iOS,
      );

      expect(adapter.supportsLostDataRecovery, isFalse);
      await expectLater(
        adapter.retrieveLostData(),
        throwsA(isA<UnsupportedError>()),
      );
      expect(fake.lostCalls, 0);
    });

    test('ordinary picks still pass through', () async {
      final ImagePickerAdapter adapter = ImagePickerAdapter(
        hostPlatform: TargetPlatform.windows,
      );
      fake.pickResult = XFile('/tmp/photo.png');

      expect(await adapter.pickImage(PickSource.gallery), '/tmp/photo.png');
      expect(fake.pickCalls, 1);
      expect(fake.lostCalls, 0);
    });
  });
}
