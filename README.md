# picker_recovery

Help a Flutter app recover a single photo when Android stops the app while the camera or gallery is open.

[![pub version](https://img.shields.io/pub/v/picker_recovery.svg)](https://pub.dev/packages/picker_recovery)
[![pub points](https://img.shields.io/pub/points/picker_recovery.svg)](https://pub.dev/packages/picker_recovery/score)
[![main CI](https://github.com/Jadex258/picker_recovery/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Jadex258/picker_recovery/actions/workflows/ci.yml)

[Watch the 31-second trailer and walkthrough](https://jadex258.vercel.app/picker-recovery/) · [Runnable example](example/README.md) · [pub.dev](https://pub.dev/packages/picker_recovery)

[![A user previews a recovered photo, confirms the expense and sees the saved receipt after restart.](https://jadex258.vercel.app/assets/picker-recovery/teaser.gif)](https://jadex258.vercel.app/picker-recovery/)

## When to use it

`image_picker` can retrieve lost data. Use `picker_recovery` if you also need to record the intended destination before launch, keep a copy of a recovered image for review, and track the user's decision.

For example, a receipt could belong to one of two expense drafts. Your app still needs to restore those drafts, check who can see the photo and ask which expense should receive it. Recovery and exactly-once delivery are not guaranteed.

## Install

```sh
flutter pub add picker_recovery
```

Upgrading from `^0.1.0`? Read the upgrade checklist below before opting into `^0.2.0`.

## Quick start

Create one `PickerRecovery` instance per app process. Reuse it for every pick and recovery action. Do not call `image_picker` alongside it. Call `close()` when retiring the owner.

```dart
import 'package:picker_recovery/picker_recovery.dart';

Future<RecoveryReport> inspectOnStartup(PickerRecovery recovery) async {
  await recovery.initialize();
  return recovery.inspectOutstanding();
}

Future<PickOutcome> pickReceipt(PickerRecovery recovery) {
  return recovery.pickImage(
    source: PickSource.gallery,
    context: PickContext(key: 'draft-42/receipt'),
  );
}

Future<RecoveryReport> recoverOnUserAction(PickerRecovery recovery) {
  return recovery.recoverLostData();
}
```

Call `inspectOnStartup` before enabling the other actions. Use your own draft and field key. Handle all three live pick outcomes separately.

- `PickCompleted` — copy the file at `path` to durable app storage before relying on it. The picker cache is temporary.
- `PickCancelled` — the live pick returned no image.
- `PickFailed` — handle the error without logging paths, identifiers or raw error details.

## After a restart

Inspect outstanding candidates and pending requests first. Inspection never consumes lost data. Review existing candidates before attempting another retrieval.

Call `recoverOnUserAction` only on explicit request or a deliberate retry. This consumes the picker's lost-data result. Check the returned report in order.

1. If `blocked` is set, no upstream read occurred. Address the block and keep unresolved work.
2. If `upstreamError` is set, the read failed. Preserve pending requests.
3. Only after a successful retrieval does `upstreamEmpty` mean no lost data was returned on that attempt. Inspection can also set this flag. Never infer cancellation from it.

Check `persistenceDegraded` and warnings before relying on stored state. Handle `RecoveryStorageException` using its `reason`. A damaged primary journal with a valid backup loads read-only until explicit repair with `recoverJournalFromBackup()`.

## Review and save

1. Explicitly select a candidate and a request from its contexts. Never choose either by list order. Context is a hint, not proof of ownership.
2. Verify the account or installation and request eligibility **before previewing private content**. Require `CopyState.complete` and a media reference. Preview only after `readMedia` succeeds. Leave incomplete or unreadable copies unresolved.
3. Ask the user to confirm the destination. Recheck the account, draft revision, field and request.
4. **Before calling `accept()`**, durably save the image and an idempotent staging record linking the candidate, request, destination and stored file. If either save is uncertain, stop and reconcile.

Your app and the package have separate stores. Reconcile the result before finalizing the attachment. See the [receipt controller](example/lib/src/receipt_controller.dart) for a local demo. Your app supplies account checks.

### Choose a resolution

- `accept(candidateId, requestId: ...)` acknowledges the chosen request. `discard(candidateId)` rejects the image. Either can delete the package copy. Save anything you need first.
- `mediaCleanupFailed` means the decision was committed but deletion was not confirmed. `alreadyResolved` does not prove which decision succeeded. Reconcile uncertain exceptions, missing media and conflicting outcomes before retrying.
- `retain(candidateId)` keeps the package copy. It leaves the request open. `abandon(requestId)` closes a pending request without resolving an outstanding candidate.

Before retaining, durably stage the full reference (`relativePath`, `length`, `ownerId`) as unconfirmed. Stop if staging is uncertain. Confirm only after observing `resolved` for that candidate with an identical reference and saving that confirmation durably. Otherwise keep it unconfirmed and reconcile. Never discard automatically after a failed retain.

## Upgrade checklist (0.1.0 -> 0.2.0)

- Before upgrading, make independent copies of important retained media and record complete original references.
- Version 0.2.0 protects retained copies during journal replay when media and ownership records are intact. Repair rolls back journal state only. It cannot restore missing bytes.
- Existing 0.1.0 copies lack deletion permission. Cleanup can refuse removal indefinitely, including after expiry. Files, requests and context can accumulate. Retryable I/O failures are reported separately.
- There is no automatic purge. `cleanup()` reports unreferenced media without deleting it. Do not downgrade a live storage root.

## Platform support

Lost-data recovery supports single images on Android. iOS and desktop pass picks through to `image_picker` and report `platformUnsupported` for recovery. Web is unsupported.

[Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Changelog](CHANGELOG.md) · [BSD 3-Clause license](LICENSE)
