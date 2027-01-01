# picker_recovery

Recover and review a single Android camera or gallery image after the app process dies during a pick.

[![pub version](https://img.shields.io/pub/v/picker_recovery.svg)](https://pub.dev/packages/picker_recovery)
[![pub points](https://img.shields.io/pub/points/picker_recovery.svg)](https://pub.dev/packages/picker_recovery/score)
[![main CI](https://github.com/Jadex258/picker_recovery/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Jadex258/picker_recovery/actions/workflows/ci.yml)

Package: [pub.dev/packages/picker_recovery](https://pub.dev/packages/picker_recovery).
Runnable example: [example/](example).

[![Android camera recovery in Flutter. The user reviews a recovered photo, confirms the draft and sees the receipt after restart.](https://jadex258.vercel.app/assets/picker-recovery/teaser.gif)](https://jadex258.vercel.app/picker-recovery/)

[Watch the 31-second trailer with sound and the technical walkthrough](https://jadex258.vercel.app/picker-recovery/)

If your app can already persist the intended draft/field before launch, call `retrieveLostData()` on your `ImagePicker` instance after restart, restore app state, confirm where the image belongs, save bytes durably, and reconcile uncertain outcomes, then `image_picker` alone may be enough. Repicking is also an acceptable product choice for some apps.

`picker_recovery` adds a small Android-only, single-image handoff around that case: one app-wide picker owner, journaled request context, a durable candidate copy when copying succeeds, and explicit `accept`, `discard`, or `retain` decisions. It does not prove request association, restore your draft, provide a transaction across your store and its journal, or guarantee exactly-once delivery.

## Install

```yaml
dependencies:
  picker_recovery: ^0.2.0
```

```sh
flutter pub add picker_recovery:^0.2.0
```

Consumers on `^0.1.0` do not receive 0.2.0 automatically; opt in by updating
the version constraint to `^0.2.0` (or an explicit 0.2.x range).

For local development in this repository, the example uses a path dependency.
To pin a specific commit during development, use a Git dependency:

```yaml
dependencies:
  picker_recovery:
    git:
      url: https://github.com/Jadex258/picker_recovery.git
      ref: <commit-or-tag>
```

Use it when an Android app picks one image from the camera or gallery and the
host process may die while the picker is in front. A normal ephemeral pick that
is never recovered does not need it.

## Upgrade checklist (0.1.0 -> 0.2.0)

Before upgrading an app that may have retained recovered media:

- Keep independent copies of important retained media outside package storage.
- Complete or record original references before upgrade (keep `relativePath`,
  `length`, and `ownerId` together for retained references you still need).
- After upgrade, all present legacy (0.1.0) files are ineligible for automatic
  removal by 0.2.0, including ordinary pre-upgrade disposal. A committed
  `accept` or `discard` can report `mediaCleanupFailed`.
- Refused cleanup can keep image bytes, candidate records, requests, and
  context indefinitely, even past expiry. Additional refused items can
  accumulate over time. Repeated cleanup passes over the same refused records
  were stable in verification.
- Retryable storage I/O is reported separately as a failed cleanup/deletion
  attempt (not a refusal). Neither outcome deletes bytes.
- There is no automatic purge, no live-root downgrade, and no restoration of
  already missing bytes.
- 0.2.0 protects retained images during journal replay only when the media and
  ownership storage are intact. It does not promise recovery from arbitrary
  device restores or already-missing bytes.
- Keep host checks before association (`accept`): confirm account, draft,
  revision, and field ownership with the user. Stage/copy bytes before
  destructive decisions.
- Keep one picker owner per process (no direct `image_picker` use alongside
  this package) and keep the Android single-image limitation in mind.

## The failure it solves

Android can destroy your app while the camera or photo picker is in front.
When the picker returns, `image_picker` may have the result in a process-local
cache that no longer belongs to a live Dart isolate. A normal `await
pickImage(...)` is gone with the dead process, and the photo appears lost.

`picker_recovery` journals the request before launching the picker, keeps
durable state across the restart, and exposes the lost result as a
**candidate** that your app can inspect before making any decision:

```dart
import 'package:picker_recovery/picker_recovery.dart';

Future<void> inspectAfterRestart(PickerRecovery recovery) async {
  // initialize() opens durable state. It can throw RecoveryStorageException
  // when storage is unavailable/corrupted/unsupported. A degraded journal can
  // load read-only; recoverJournalFromBackup() is the explicit repair.
  await recovery.initialize();

  // Inspection only: reads durable package state and does not consume
  // upstream lost data.
  final RecoveryReport survived = await recovery.inspectOutstanding();

  for (final RecoveredCandidate candidate in survived.outstanding) {
    // Review each candidate explicitly. A candidate context is a hint, not
    // proof of account, draft, field, or ownership.
    if (candidate.copyState == CopyState.complete && candidate.media != null) {
      // Copy completion is recorded, but it does not prove current readability.
      // Show a preview only after a successful read, and handle read failure
      // before any attachment or resolution.
    } else {
      // The copy is incomplete or unavailable. Leave it unresolved and
      // reconcile it explicitly; do not guess.
    }
  }

  // If there is no outstanding candidate, offer a separate explicit user
  // action or documented retry that calls recoverLostData().
}
```

## Status

Version 0.2.0 includes the public domain models, the versioned recovery
journal, the durable media store, the recovery coordinator, an `image_picker`
adapter and the public `PickerRecovery` API.

Version 0.2.0 also fixes retained-image handling: a retained copy is protected
from later package cleanup and is not deleted after journal backup recovery or
replay. In 0.1.0, restoring an older journal could make an already retained
image appear unresolved. A later accept, discard, or cleanup of a replayed
decision could delete the file. Repair alone did not delete it in the
reproduced case. In 0.2.0, cleanup reports a temporary error reading a
deletion-permission record as a failed attempt that can be retried. Missing or
invalid permission causes cleanup to refuse deletion. The 0.1.0 limitations
remain relevant for apps still on 0.1.0.

## Platform support

- **Android**: camera and gallery picks, plus explicit lost-data recovery.
- **iOS and desktop**: ordinary picks pass through `image_picker`. Lost-data
  recovery is Android only; `recoverLostData()` reports
  `RecoveryBlock.platformUnsupported` and never calls the plugin.
- **Web**: not supported. The package uses `dart:io` for its private storage.

## Usage

### Open the owner once

```dart
import 'package:picker_recovery/picker_recovery.dart';

Future<PickOutcome> openRecovery() async {
  final PickerRecovery recovery = PickerRecovery();
  await recovery.initialize();
  try {
    return await pickImage(recovery);
  } finally {
    await recovery.close();
  }
}
```

### Pick an image

```dart
Future<PickOutcome> pickImage(PickerRecovery recovery) async {
  final PickOutcome outcome = await recovery.pickImage(
    source: PickSource.gallery,
    context: PickContext(key: 'draft-42/receipt'),
  );

  // PickCompleted: the path is ephemeral picker-cache output; copy it durably
  // before relying on it.
  // PickCancelled: normal empty result; not a lost-data read.
  // PickFailed: handle the failure in host code without logging raw errors.
  return outcome;
}
```

### After a restart

Nothing is read from the picker automatically. Start with `initialize()` and
`inspectOutstanding()` as shown above. Handle already outstanding candidates
first. If inspection finds no outstanding candidates, or only incomplete/unreadable
copies, do not guess and do not resolve anything automatically.

Call `recoverLostData()` only from a separate explicit user action or a
documented retry path. It is destructive upstream. Review the returned report in
order: check `blocked` first (no upstream read was attempted, for example degraded
journal, platform unsupported, or an outstanding candidate already exists), then
`upstreamError` (the read failed). Only after confirming there was no block and no
error should you interpret `upstreamEmpty` as "no lost data was returned on that
successful upstream read attempt". `upstreamEmpty` can also be true for inspection
reports or blocked calls, so the flag alone is not enough. Never infer cancellation;
pending work may still need another explicit check or a deliberate abandon decision.

When a complete candidate exists, the host handoff must stay explicit:

1. Select one specific candidate and one specific context/request. Never pick the first candidate or first request automatically.
2. Show a preview. Treat candidate context as a hint, not proof.
3. Verify the current host account or installation, draft revision, field, and request eligibility. Ask the user to confirm the destination.
4. Before `accept`, durably save the bytes and an idempotent staged host record (candidate, request, draft/revision, install/field, and media reference as your app needs).
5. If either host save fails or is uncertain, stop. Leave the candidate unresolved and reconcile before continuing.
6. After `accept`, distinguish final host indexing from package resolution. `mediaCleanupFailed` means the decision was saved but package cleanup did not prove deletion. `alreadyResolved` does not prove acceptance for the selected request. Missing or unavailable media and thrown exceptions need explicit reconciliation; a thrown accept can be uncertain.

The runnable receipt example shows this host-side sequence:
[`example/lib/src/receipt_controller.dart`](example/lib/src/receipt_controller.dart)
and [`example/README.md`](example/README.md). The sample is scoped to a local
demo; it does not implement every production account check.

`accept` and `discard` persist the decision before any package deletion
attempt. Deletion happens only when the package can prove the copy is
disposable; otherwise the decision is committed and the copy may remain. Save
what you need first, or call `retain`, which is the only keep operation:

If you need to keep the file, use `retain(candidateId)` as a separate explicit
decision. Do not turn a failed retain into `discard`. If the user chooses to
reject the file, use a separate explicit `discard` decision after review.

Safe retain sequence (see the receipt controller for a full host-side example:
[`example/lib/src/receipt_controller.dart`](example/lib/src/receipt_controller.dart)):

1. Save the complete expected reference durably as **unconfirmed** before calling `retain` (`relativePath`, `length`, `ownerId` for the same candidate). If that staging write fails or is uncertain, stop and reconcile; do not call `retain`.
2. Call `retain(candidateId)`. It returns a `ResolutionResult`; on `resolved` it includes the retained `StoredMedia` reference.
3. Confirm the reference only after a witnessed `resolved` result for the same candidate whose returned `relativePath`, `length` and `ownerId` match the staged reference, and after that confirmation is durably saved.
4. If confirmation save fails, keep the reference unconfirmed and reconcile. If the result is `alreadyResolved`, `notFound`, `mediaUnavailable`, a mismatch, or an uncertain exception, keep it unconfirmed and reconcile explicitly. `mediaUnavailable` can come from a failed readability check; retry may be appropriate, but it is not guaranteed to succeed.
5. Never use readability, candidate presence/absence, current status, or `alreadyResolved` as proof of the earlier decision. Journal repair can replay an already retained file.

A retained reference is caller data. An unconfirmed reference may still help reconciliation, but it is not proof of ownership and may not be usable later. Keep an independent durable copy when the image matters.

`retain` does not close the correlated request. A pending request stays
pending until `accept`, `discard` or `abandon`. `abandon(requestId)` closes one
pending request without resolving an outstanding candidate.
`cleanup()` removes expired tombstones, reports unreferenced media and never
deletes it. A cleanup refusal can persist. Keep an independent durable copy of
important images before relying on package cleanup.

For present legacy (0.1.0) files without a deletion-permission record, 0.2.0
refuses automatic deletion, including ordinary pre-upgrade disposal. A committed
`accept` or `discard` can return `mediaCleanupFailed`. Refused cleanup can keep
image bytes, candidate records, associated requests and context indefinitely
after expiry. Repeated cleanup passes over the same refused records were stable
in verification, but additional refused items can accumulate over time.

A cleanup refusal means safe deletion was not proven. A retryable storage I/O
failure is reported separately as a failed cleanup/deletion attempt. Neither
outcome deletes bytes. If housekeeping is interrupted after an image file is
removed, a small permission record can remain; it is not reusable and is not
counted as image data. Older 0.1.0 readers cannot read new-format package
copies. Do not downgrade a live store. Journal backup recovery rolls back
journal state only; it does not undo media-copy or media-protection side
effects.

### Accept, discard or retain

The three decisions are deliberate and terminal for the candidate:

| Decision | What it does | Media |
| --- | --- | --- |
| `accept(candidateId, requestId: ...)` | Acknowledges the image for one explicitly chosen request | Decision persisted; package copy deleted only when safe deletion is proven |
| `discard(candidateId)` | Rejects the image | Decision persisted; package copy deleted only when safe deletion is proven |
| `retain(candidateId)` | Keeps the image for the caller | Protected from package deletion; package cleanup does not delete it |

Save any bytes you need before `accept` or `discard`. `retain` returns a
`ResolutionResult`; when the result is `resolved`, it includes the retained
`StoredMedia` reference. Persist `relativePath`, `length` and `ownerId` together
or you will only have metadata after a restart. A repeated call returns
`alreadyResolved` and does not repeat media work.

### Check the host before associating

The package cannot see your account or your drafts. Before calling `accept`,
check that the signed-in account, draft existence, draft revision and field
ownership still match the candidate context, then ask the user. A context is a
hint, not a match.

## Example app

[`example/`](example) is a runnable Android app that attaches a receipt to one
of two expense drafts. It shows normal ephemeral picks, explicit lost-data
recovery, candidate review, host checks at confirmation, durable host storage,
discard, retain and abandonment.

Before a destructive decision the example writes the receipt bytes and a small
record of the image, chosen request and target draft to host storage. `accept`
runs only after both writes succeed. If the host index cannot be updated after
`accept`, the saved copy stays listed for an explicit retry, attach or delete;
it is never removed automatically. A crash between the host byte write and the
metadata write can leave an unreferenced file, and a package decision followed
by a failed host write needs one deliberate reconciliation. The example does
not claim exactly-once delivery or a transaction across the two stores.

```sh
cd example
flutter pub get
flutter test
flutter run -d <android-device-id>
```

## Android process-death walkthrough

This is the short, reproducible shape used during development. It needs an
Android emulator or device and the example app.

1. Start the example, select a draft and tap **Attach receipt (gallery)**.
2. While the picker is open, background the host and kill the app process with
   `adb shell am kill --user 0 com.jadex.picker_recovery_example`. Verify with
   `adb shell pidof com.jadex.picker_recovery_example` that it is gone.
3. Return to the picker task, choose a photo, then return to the app.
4. Tap **Check for lost pick**. An empty result means "not yet": pending work
   stays and another explicit check is offered.
5. Review the candidate, choose one context, compare the preview with the
   active draft and confirm. The app saves the bytes to host storage before it
   accepts.

On API 35 the gallery picker is a translucent sheet. Returning to it recreates
the host **behind** the picker before the photo is selected. The camera is full
screen, so there the host is absent until the shutter and confirmation. An
activity recreation control was attempted but was inconclusive; it is not
evidence of process death. These observations come from one API 35 emulator,
not a physical device.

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
- In 0.1.0, restoring an older journal could make an already retained image
  appear unresolved. A later accept, discard, or cleanup of a replayed decision
  could delete the file. Repair alone did not delete it in the reproduced case.
  In 0.2.0, a retained copy is protected from later package cleanup after
  journal backup recovery or replay when media and ownership storage are intact.
  Cleanup reports a temporary error reading a deletion-permission record as a
  failed attempt that can be retried. Missing or invalid permission causes
  cleanup to refuse deletion. This does not promise recovery from arbitrary
  device restores or already-missing bytes, and journal backup recovery rolls
  back journal state only (independent storage rollback is not coordinated).
- All present legacy (0.1.0) copies are ineligible for automatic removal by
  0.2.0 because they have no deletion-permission record, including ordinary
  pre-upgrade disposal. A committed `accept` or `discard` can report
  `mediaCleanupFailed`. Refused cleanup can keep image bytes, records, requests
  and context indefinitely, even past expiry; repeated passes over the same
  refused records were stable in verification, but additional refused items can
  accumulate. Retryable storage I/O is reported separately as a failed
  cleanup/deletion attempt. There is no automatic purge, no live-root
  downgrade, and no restoration of already missing bytes.
- Journal backup recovery rolls back journal state only. It can replay an
  already retained file. Current status, readability and `alreadyResolved` do
  not prove which earlier decision occurred.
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
The exact minimum was verified with Flutter 3.47.0 (bundled Dart 3.13.0) on an
isolated SDK: dependency resolution, analysis, the package tests and the
example tests passed. Development and CI currently use Flutter 3.47.5
(Dart 3.13.4). Other versions inside the declared range are not tested.
Android observations come from one API 35 `google_apis/x86_64` emulator, not
physical devices.

A full `pub downgrade` can resolve `platform 3.0.0`, which no longer compiles
with Dart 3.13. That is a transitive dependency limitation, not an SDK
constraint failure. Normal resolution is unaffected, and the package ships no
override.

```sh
flutter pub get
dart format --output=none --set-exit-if-changed .
flutter analyze --fatal-infos
flutter test
flutter test --coverage

cd example
flutter pub get
flutter analyze --fatal-infos
flutter test
flutter build apk --debug
```

Continuous integration runs the package checks and the example checks on
`ubuntu-latest` with Flutter 3.47.5, for pull requests targeting `main`, pushes
to `main` and manual dispatches (`.github/workflows/ci.yml`).

## Tested versions

- Flutter 3.47.0, Dart 3.13.0 (isolated SDK; exact declared minimum)
- Flutter 3.47.5, Dart 3.13.4 (installed environment and CI)
- `image_picker` 1.2.4, `image_picker_android` 0.8.13+25
- `path_provider` 2.1.7, `path_provider_android` 2.3.2
- Android 15 / API 35 emulator (`google_apis`, x86_64)

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the quickest way to make a small docs fix, how to run the root and example checks, and the recovery-change checklist. For security reports, use [SECURITY.md](SECURITY.md).

## License

BSD 3-Clause. Copyright (c) 2026 Jadex258. See [LICENSE](LICENSE).
