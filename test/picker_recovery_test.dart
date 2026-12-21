import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// The public entrypoint import is itself a compilation check: this test file
// does not build when the entrypoint is missing or broken.
import 'package:picker_recovery/picker_recovery.dart';
import 'package:yaml/yaml.dart';

void main() {
  late Map<Object?, Object?> pubspec;

  setUpAll(() {
    final Object? document = loadYaml(File('pubspec.yaml').readAsStringSync());
    pubspec = document! as Map<Object?, Object?>;
  });

  group('package identity', () {
    test('declares the intended package name', () {
      expect(pubspec['name'], 'picker_recovery');
    });

    test('keeps the release policy: package publishable, example not', () {
      // The package is the release candidate, so it has no publication guard.
      expect(pubspec.containsKey('publish_to'), isFalse);

      // The example is an application and must stay explicitly unpublished.
      final Object? exampleDocument = loadYaml(
        File('example/pubspec.yaml').readAsStringSync(),
      );
      final Map<Object?, Object?> example =
          exampleDocument! as Map<Object?, Object?>;
      expect(example['publish_to'], 'none');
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
  });

  group('public entrypoint', () {
    test('exposes the domain types', () {
      expect(PickSource.values, <PickSource>[
        PickSource.camera,
        PickSource.gallery,
      ]);
      expect(CandidateOutcome.values, <CandidateOutcome>[
        CandidateOutcome.candidate,
        CandidateOutcome.ambiguous,
        CandidateOutcome.orphaned,
        CandidateOutcome.expired,
        CandidateOutcome.conflicting,
        CandidateOutcome.unknown,
      ]);
      expect(CopyState.values, <CopyState>[
        CopyState.none,
        CopyState.pending,
        CopyState.complete,
        CopyState.failed,
      ]);
      expect(ResolutionStatus.values, <ResolutionStatus>[
        ResolutionStatus.resolved,
        ResolutionStatus.alreadyResolved,
        ResolutionStatus.notFound,
        ResolutionStatus.mediaUnavailable,
        ResolutionStatus.mediaCleanupFailed,
      ]);

      expect(PickContext(key: 'draft').metadata, isEmpty);
      expect(const PickCancelled(), isA<PickOutcome>());
    });
  });
}
