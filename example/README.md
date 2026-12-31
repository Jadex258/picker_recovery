# Receipt recovery example

A small Android Flutter app that attaches a receipt to one of two fictional
expense drafts:

- **Client lunch** - 48.50
- **Taxi to airport** - 31.20

The example uses only the public `picker_recovery` API. There is no `src`
import, no direct `image_picker` call, no journal edit and no test hook in the
package. All images are synthetic.

## What it shows

- One `PickerRecovery` owner for the whole app. It is initialized on launch,
  then `inspectOutstanding()` is called. Nothing reads lost data at startup.
- A normal gallery or camera pick returns an **ephemeral** picker path. The
  app can save it into its own storage, but the picker copy is not durable.
- After a process death, an explicit **Check for lost pick** button calls
  `recoverLostData()`. An empty read keeps pending work. It offers another
  check or a deliberate abandonment.
- A recovered image is always reviewed. The request context is shown as a
  hint, never as proof. The draft is chosen by the host, not by the package.
- Confirmation rechecks the host installation id, the active draft, the draft
  revision, the field, the request window and the candidate's current
  eligibility. Then the bytes **and** a record of the image, chosen request and
  draft are saved into host-owned storage **before** `accept` deletes the
  package copy.
- A failed host save leaves the candidate unresolved and never calls `accept`.
- If the host index fails after `accept`, the saved copy stays listed for
  reconciliation. It is not deleted, and the app does not claim the candidate
  is still outstanding.
- `alreadyResolved` does not prove that the selected request was accepted. The
  saved copy is kept and must be reviewed before it is attached.
- Repeated confirmation reuses the saved copy and does not duplicate an
  attachment.
- **Discard** is a confirmed destructive decision. **Keep a copy** is
  `retain`: on success it transfers responsibility for the existing file to
  the host only as witnessed by that successful retain. The full reference,
  including `relativePath`, `length` and `ownerId`, is saved before the call,
  so a later host save failure still leaves an **unconfirmed** reference that
  may help reconciliation, but it is not proof of ownership and may not be
  usable later.
- A retained reference is confirmed only when this app witnesses a successful
  `retain` for the same candidate and a matching `relativePath`, `length` and
  `ownerId`. Journal repair can replay an already retained file.
- Readable bytes, candidate presence or absence, current status, and
  `alreadyResolved` do not prove which earlier decision happened or who owns
  the file now. Reading bytes never confirms ownership. The app offers an
  explicit retry while the matching candidate is outstanding, and removing a
  reference never deletes the file. Retain does not close the pending request,
  so the app can abandon that request explicitly.
- The saved attachments survive an app restart.

## Run it

From this directory:

```bash
flutter pub get
flutter run -d <android-device-id>
```

Build a debug APK:

```bash
flutter build apk --debug
```

Run the tests:

```bash
flutter test
```

The application id is `com.jadex.picker_recovery_example`. The app needs no
network, analytics or external service. It uses an Android photo picker and
the camera app.

## Try a process death

1. Select a draft and tap **Attach receipt (gallery)**.
2. With the picker open, press Home and kill the host process from
   `adb shell am kill --user 0 com.jadex.picker_recovery_example`.
3. Return to the task, choose a photo, then return to the app.
4. Tap **Check for lost pick**.
5. Choose one request context, load the preview, and tap **Attach to active
   draft**. Confirm the draft and field in the dialog.

The camera is full screen, so the host can be killed before the shutter and
confirmation. The gallery picker is translucent: returning to it recreates
the host behind the picker before the photo is chosen.

## Layout

- `lib/main.dart` - composition root.
- `lib/src/gateway.dart` - the example's narrow public-API wrapper.
- `lib/src/host_store.dart` - host-owned attachment and reference storage.
- `lib/src/models.dart` - drafts, attachments and host state.
- `lib/src/receipt_controller.dart` - all async actions and checks.
- `lib/src/app.dart` - Material UI.

## Limits

Recovery is Android only. The app cannot prove that a recovered file belongs
to a request; it asks. It cannot recover a file after the upstream payload was
consumed and the host died before the durable copy. It cannot retry a copy
after restart because the persisted schema has no source locator. The
readability probe is not a lock, and `ownerId` is identity, not
authentication.

Host storage is durable but not transactional with the package. A crash
between the host byte write and the metadata write can leave an unreferenced
file. After `accept`, a failed host index write leaves a saved copy that needs
an explicit decision; the app does not retry it silently. A retained reference
can stay unconfirmed if the process dies around `retain`: the app cannot tell
whether the package committed, so it keeps the full reference and says so
instead of claiming the file was kept. There is no exactly-once promise across
the two stores.

Upgrade caution (0.1.0 -> 0.2.0): present legacy files and associated context
may remain indefinitely; there is no automatic purge, no live-store downgrade,
and no restoration of already-missing bytes. Keep independent important copies
and keep full retained references (`relativePath`, `length`, `ownerId`)
together.
