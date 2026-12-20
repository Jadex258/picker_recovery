# picker_recovery

Recovers a single image picked from the camera or the gallery when Android
killed the host process before the result reached the app.

## Status

Early development. This repository currently contains the package scaffold,
continuous integration, the public domain models for pick contexts, recovered
candidates and normal pick results, the internal versioned recovery journal
with a file-backed store, the internal durable media store, and the internal
recovery coordinator with a deterministic picker boundary. The platform
adapter and the public coordinator export are not implemented yet, and the
package is not published on pub.dev (`publish_to: none`).

## Scope

- Android only.
- Single image, from the camera or the gallery.
- Explicit recovery: the app asks for lost data after a restart. Nothing is
  read at startup automatically.
- A recovered file is reported as a candidate with request context. The package
  never claims that it is proven to belong to a request, and the app must
  check the account and draft ownership and confirm with the user before
  associating it.

Not in scope for 0.1.0: video, multi-select, iOS or other platforms, background
workers, database storage and encryption.

## Limitations

- Image picker results carry no request identity, so association is always a
  candidate, never proof.
- Recovery can read empty while the picker result is still arriving. An empty
  read is not a cancellation and does not clear pending state.
- There is no exactly-once guarantee. A crash after Android consumes the result
  but before the package stores a copy can lose the image.
- An interrupted or failed durable copy cannot be retried after a restart: the
  journal schema does not retain the upstream source locator.
- While an unacknowledged recovered candidate exists, the coordinator does not
  perform another destructive upstream read.
- A journal that is running from a backup generation is read-only until an
  explicit journal recovery. No backup is restored automatically.
- Cleanup never deletes unreferenced media. It reports those files for
  reconciliation, because inventory alone cannot prove ownership.

## Development

The declared SDK constraints are Dart `^3.13.0` and Flutter `>=3.47.0`.
Development and CI have only been verified with Flutter 3.47.5 (Dart 3.13.4);
other versions inside the declared range are not tested.

```sh
flutter pub get
dart format --output=none --set-exit-if-changed .
flutter analyze --fatal-infos
flutter test
```

Continuous integration runs the same checks for pull requests targeting
`main`, pushes to `main` and manual dispatches (`.github/workflows/ci.yml`).

## License

Not selected yet.
