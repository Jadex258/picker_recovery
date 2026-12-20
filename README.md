# picker_recovery

Recovers a single image picked from the camera or the gallery when Android
killed the host process before the result reached the app.

## Status

Early development, version 0.1.0. The package is not published on pub.dev
(`publish_to: none`). It contains the public domain models, the versioned
recovery journal, the durable media store, the recovery coordinator, a real
`image_picker` adapter and the public `PickerRecovery` API.

## Platform support

- **Android**: camera and gallery picks, plus explicit lost-data recovery.
- **iOS and desktop**: ordinary picks pass through `image_picker`. Lost-data
  recovery is Android only; `recoverLostData()` reports
  `RecoveryBlock.platformUnsupported` and never calls the plugin.
- **Web**: not supported. The package uses `dart:io` for its private storage.

## Usage

Add the repository as a path or git dependency (it is not on pub.dev), then:

```dart
import 'dart:typed_data';

import 'package:picker_recovery/picker_recovery.dart';

final PickerRecovery recovery = PickerRecovery();
await recovery.initialize();

final PickOutcome outcome = await recovery.pickImage(
  source: PickSource.gallery,
  context: PickContext(key: 'draft-42/receipt'),
);

if (outcome is PickCompleted) {
  // The picker path is ephemeral: copy the file before relying on it.
  final String ephemeralPath = outcome.path;
} else if (outcome is PickCancelled) {
  // A normal empty result. This is not a lost-data read.
} else if (outcome is PickFailed) {
  final Object error = outcome.error;
}

// After a restart, ask explicitly. Nothing is read automatically.
final RecoveryReport report = await recovery.recoverLostData();
for (final RecoveredCandidate candidate in report.outstanding) {
  // A candidate context is not proof. Check the current account and draft,
  // show the image and ask the user before confirming.
  if (candidate.copyState == CopyState.complete) {
    final Uint8List bytes = await recovery.readMedia(candidate.media!);
  }
}

await recovery.close();
```

A durable reference can be read after a restart with `readMedia`. The method
validates the reference against the package layout and rejects invalid paths,
traversal, symbolic-link escapes, missing files and unrelated references.

### Confirming a recovery

`accept` associates a candidate with one explicitly chosen request and
requires its `requestId`:

```dart
final ResolutionResult accepted = await recovery.accept(
  candidate.id,
  requestId: report.pendingPicks.single.requestId,
);
```

`accept` and `discard` are destructive: the decision is persisted, then the
package copy is deleted. Save what you need first, or call `retain`, which is
the only keep operation and transfers the media to the caller. Both `accept`
and `retain` return `ResolutionStatus.mediaUnavailable` when there is no
complete, readable copy. `discard` still works for such a candidate, and a
repeated resolution returns `alreadyResolved`.

`abandon(requestId)` closes one pending request without resolving an
outstanding candidate. `cleanup()` removes expired tombstones, reports
unreferenced media and never deletes it. `inspectOutstanding()` lists durable
state without touching the picker.

## Ownership

One `PickerRecovery` instance owns one private root. Use one instance and one
outstanding operation per root, and do not use `image_picker` directly
elsewhere in the app at the same time: Android keeps a single destructive
lost-data slot. Cross-process and cross-isolate ownership is the caller's
responsibility.

By default the root is `picker_recovery` under the application support
directory, which is app-private persistent storage on Android. Pass
`directory:` to choose another private root.

## What the package does not promise

- No automatic startup recovery, no timers and no exactly-once processing.
- No proof that a recovered file belongs to a request. Association always
  needs host checks and user confirmation.
- No retry of a failed durable copy after a restart: schema v1 does not keep
  the upstream source locator.
- An empty lost-data read is not a cancellation and does not clear pending
  state. Recovery can run too early while the picker result is still arriving.
- Upstream consumption happens before the durable copy. A crash between them
  can lose the payload.
- Unreferenced media is reported for reconciliation, never deleted
  automatically.

## Dependencies

- `image_picker`: camera, gallery and the Android lost-data API.
- `path_provider`: the default app-private support directory.

Both are used through their documented public APIs; no transitive dependency is
imported by the package.

## Development

The declared SDK constraints are Dart `^3.13.0` and Flutter `>=3.47.0`.
Development and CI have only been verified with Flutter 3.47.5 (Dart 3.13.4);
other versions inside the declared range are not tested.

```sh
flutter pub get
dart format --output=none --set-exit-if-changed .
flutter analyze --fatal-infos
flutter test
flutter test --coverage
```

Continuous integration runs the same checks for pull requests targeting
`main`, pushes to `main` and manual dispatches (`.github/workflows/ci.yml`).

## License

Not selected yet.
