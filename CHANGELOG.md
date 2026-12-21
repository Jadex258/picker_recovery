## 0.1.0

- Initial package scaffold and continuous integration.
- Public domain models for pick contexts with bounded JSON metadata, candidate
  contexts and outcomes, recovered durable media, and normal pick results.
- Internal versioned recovery journal with atomic file-backed persistence, a
  last known valid generation, strict schema validation and explicit degraded
  state handling.
- Internal durable media storage with streaming copies, collision-safe
  destinations, length verification, explicit ownership checks and confined,
  idempotent cleanup.
- Internal recovery coordinator that journals a request before launching,
  serializes state changes, shares one destructive recovery read between
  concurrent callers, classifies recovered payloads at a persisted instant and
  requires explicit acknowledgement. `retain` is the only keep operation;
  accept and discard delete owned media after persisting the decision. Cleanup
  reports unreferenced media without deleting it.
- Real `image_picker` adapter. Android lost-data responses are normalized
  without double counting the legacy single-file accessor, without truncating
  multiple files and without trusting a type when an error contradicts it.
  Unsupported platforms refuse lost-data reads without calling the plugin.
- Public `PickerRecovery` API with `initialize`, `pickImage`,
  `recoverLostData`, `inspectOutstanding`, `readMedia`, `accept`, `discard`,
  `retain`, `abandon`, `recoverJournalFromBackup`, `cleanup` and `close`, plus
  public recovery and cleanup reports.
- Verified reads of durable media references. Invalid layouts, traversal,
  symbolic-link escapes, missing files and unrelated references are rejected.
- `accept` and `retain` now require a complete, readable durable copy and
  return the new `ResolutionStatus.mediaUnavailable` otherwise. `discard`
  remains available, and repeated resolutions stay idempotent.
- Media read references are bound to the durable identity of the media root.
  A reference issued by one root is refused by another, and a path and length
  constructed by the caller are metadata, not a read handle.
- `initialize`, explicit backup recovery and every call that reloads state
  report `RecoveryStorageException` with an unsupported-version, corrupted or
  unavailable reason instead of leaking internal journal exceptions. Original
  files are preserved.
- Dependencies: `image_picker` for picking and lost data, `path_provider` for
  the default app-private storage root.
- Runnable Android example under `example/`: two fictional expense drafts, one
  app-wide owner, explicit lost-pick checks, candidate review with host checks
  at confirmation, host-owned durable storage before accept, discard, retain
  with the full media reference, and explicit abandonment. A staged host record
  keeps the bytes, chosen request and draft identity across a failed accept or
  host index write, and an explicit reconciliation path replaces automatic
  deletion. Retained references stay marked unconfirmed until a successful
  retain is witnessed for the same image and matching reference; readable
  bytes never confirm ownership. The example has its own widget and controller
  tests, and CI runs them from `example/`.
- Documentation now leads with the failure the package solves, gives a minimal
  runnable flow and exact unpublished-checkout installation commands, and
  explains recovery timing, candidate checks, mutually exclusive decisions,
  degraded storage, platform support, the loss window and the API 35 emulator
  observations.
