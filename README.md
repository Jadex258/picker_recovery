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

Add the repository as a path or git dependency (it is not on pub.dev).

### Open the owner once

```dart
import 'package:picker_recovery/picker_recovery.dart';

Future<void> openRecovery() async {
  final PickerRecovery recovery = PickerRecovery();
  await recovery.initialize();
  try {
    await pickImage(recovery);
  } finally {
    await recovery.close();
  }
}
```

### Pick an image

```dart
Future<void> pickImage(PickerRecovery recovery) async {
  final PickOutcome outcome = await recovery.pickImage(
    source: PickSource.gallery,
    context: PickContext(key: 'draft-42/receipt'),
  );

  if (outcome is PickCompleted) {
    final String ephemeralPath = outcome.path;
    // The picker path is ephemeral: copy the file before relying on it.
    print(ephemeralPath);
  } else if (outcome is PickCancelled) {
    // A normal empty result. This is not a lost-data read.
  } else if (outcome is PickFailed) {
    final Object error = outcome.error;
    print(error);
  }
}
```

### After a restart

Nothing is read from the picker automatically. Inspect durable state, then ask
for lost data explicitly.

```dart
import 'dart:typed_data';

import 'package:picker_recovery/picker_recovery.dart';

Future<void> recoverAfterRestart(PickerRecovery recovery) async {
  await recovery.initialize();

  final RecoveryReport survived = await recovery.inspectOutstanding();
  for (final RecoveredCandidate candidate in survived.outstanding) {
    if (candidate.copyState != CopyState.complete) {
      continue;
    }
    // Readable only while this owner issued the reference.
    final Uint8List bytes = await recovery.readMedia(candidate.media!);
    print(bytes.length);
  }

  // The explicit, destructive upstream read.
  final RecoveryReport recovered = await recovery.recoverLostData();
  if (recovered.blocked != null) {
    print(recovered.blocked);
    return;
  }
  if (recovered.outstanding.isEmpty) {
    return;
  }

  final RecoveredCandidate candidate = recovered.outstanding.first;
  // Check the current account and draft, show the image, and ask the user
  // before confirming. A candidate context is not proof of association.
  if (recovered.pendingPicks.isNotEmpty) {
    final ResolutionResult accepted = await recovery.accept(
      candidate.id,
      requestId: recovered.pendingPicks.first.requestId,
    );
    print(accepted.status);
  }
}
```

`accept` and `discard` delete the package copy after persisting the decision.
Save what you need first, or call `retain`, which is the only keep operation:

```dart
Future<void> keepOrReject(PickerRecovery recovery, String candidateId) async {
  final ResolutionResult kept = await recovery.retain(candidateId);
  if (kept.status == ResolutionStatus.resolved) {
    final Uint8List bytes = await recovery.readMedia(kept.media!);
    print(bytes.length);
  } else if (kept.status == ResolutionStatus.mediaUnavailable) {
    // No complete, readable copy. Discard it instead.
    final ResolutionResult discarded = await recovery.discard(candidateId);
    print(discarded.status);
  }
}
```

`retain` does not close the correlated request. A pending request stays
pending until `accept`, `discard` or `abandon`. `abandon(requestId)` closes one
pending request without resolving an outstanding candidate.
`cleanup()` removes expired tombstones, reports unreferenced media and never
deletes it.

## Ownership

One `PickerRecovery` instance owns one private root. One application process
must own the picker exclusively: do not use `image_picker` directly, or a
second recovery owner, even with a different root. Android keeps a single
destructive lost-data slot shared by every picker call in the process.

By default the root is `picker_recovery` under the application support
directory, which is app-private persistent storage on Android. Pass
`directory:` to choose another private root.

Read references are bound to an owner identity stored with the media root.
Preserve that root and do not copy its identity to another root: replacing or
sharing the identity changes which references are accepted. A reference you
persist yourself is caller data. Reconstruct it with its owner identity if it
must stay readable, and trust it exactly as much as you trust the rest of your
own storage. The package cannot authenticate a value that passed through your
storage.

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
- A media reference is bound to the owner that issued it. A path and length you
  persist yourself are metadata, not a read handle. The owner identity is an
  identity, not an authentication proof.

## Storage errors

`initialize`, `recoverJournalFromBackup` and any call that must reload state
throw `RecoveryStorageException` for unsupported future versions, corruption or
unavailable storage. Use its `reason` instead of parsing the message. Original
files are preserved. A damaged primary with a valid backup loads read-only
instead, and `recoverJournalFromBackup()` is the explicit repair.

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
