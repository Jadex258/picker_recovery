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
- Dependencies: `image_picker` for picking and lost data, `path_provider` for
  the default app-private storage root.
