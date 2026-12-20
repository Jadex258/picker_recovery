import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// The public entrypoint import is itself a compilation check: this test file
// does not build when the entrypoint is missing or broken.
import 'package:picker_recovery/picker_recovery.dart' as picker_recovery;
import 'package:yaml/yaml.dart';

void main() {
  late Map<Object?, Object?> pubspec;

  setUpAll(() {
    final Object? document = loadYaml(File('pubspec.yaml').readAsStringSync());
    pubspec = document! as Map<Object?, Object?>;
  });

  group('package identity', () {
    test('declares the intended package name and version', () {
      expect(pubspec['name'], 'picker_recovery');
      expect(pubspec['version'], '0.1.0');
    });

    test('is configured as an unpublished development package', () {
      expect(pubspec['publish_to'], 'none');
    });

    test('has a descriptive summary instead of a template placeholder', () {
      final String description = pubspec['description']! as String;
      expect(description.length, greaterThanOrEqualTo(60));
      expect(description.toLowerCase(), isNot(contains('new flutter package')));
    });

    test('declares SDK constraints for supported toolchains', () {
      final Map<Object?, Object?> environment =
          pubspec['environment']! as Map<Object?, Object?>;
      expect(environment['sdk'], isNotNull);
      expect(environment['flutter'], isNotNull);
    });

    test('exposes the package version from the public entrypoint', () {
      expect(picker_recovery.pickerRecoveryVersion, pubspec['version']);
    });
  });

  group('public entrypoint', () {
    test('exists at the documented import path', () {
      final File entrypoint = File('lib/picker_recovery.dart');
      expect(entrypoint.existsSync(), isTrue);
      expect(entrypoint.readAsStringSync(), contains('library;'));
    });
  });
}
