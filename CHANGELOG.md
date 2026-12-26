## Unreleased

- Corrected transient permission-read I/O handling so operational storage read failures are reported as failed (not refused) and can be retried without reminting deletion rights.
- Documented that a housekeeping interruption can leave an orphan permission record after image deletion; the record is not reusable and does not count as an image.

## 0.1.0

First release of `picker_recovery`.

### What it does

- Recovers a single camera or gallery image that Android lost when the host
  process died before the result reached the app. A pick is journaled before
  the platform picker opens, and the lost result is exposed as a candidate
  after a restart.
- Keeps a durable, versioned recovery journal and a durable media store with
  ownership-bound read references. Unresolved work survives restarts.
- Exposes `PickerRecovery` with `initialize`, `pickImage`, `recoverLostData`,
  `inspectOutstanding`, `readMedia`, `accept`, `discard`, `retain`, `abandon`,
  `recoverJournalFromBackup`, `cleanup` and `close`, plus public recovery and
  cleanup reports.

### Integration requirements

- Use one app-wide picker owner per process. Do not call `image_picker`
  directly or create a second recovery owner, even with another storage root.
- Check the account, draft and field yourself, show a preview and ask the user
  before associating a recovered file. A candidate context is a hint, not a
  match. Nothing is attached automatically.
- Save any bytes you need before `accept` or `discard`. After a decision the
  package deletes its media copy. `retain` is the only keep operation and
  transfers responsibility for the existing file to the caller; persist the
  full `StoredMedia` reference including `ownerId`.
- Treat an empty lost-data read as "not yet", not as cancellation. Pending
  work is kept.
- Keep the media root stable. Its owner identity is part of the read handle.

### Platform support

- Android: camera and gallery picks and explicit lost-data recovery.
- iOS and desktop: ordinary picks through `image_picker`; lost-data recovery
  reports `RecoveryBlock.platformUnsupported` without calling the plugin.
- Web: not supported (`dart:io` private storage).

Requires Dart `^3.13.0` and Flutter `>=3.47.0`.

### Limitations

- No exactly-once delivery and no automatic startup recovery.
- The upstream picker consumes the result before the durable copy. A crash
  between those steps can lose the payload, and the copy is not retried after
  a restart because schema v1 keeps no source locator.
- A recovered file is a candidate, never a proven match.
- The readability probe is not a lock. `ownerId` is identity, not
  authentication.
- Cleanup reports unreferenced media and never deletes it automatically.
