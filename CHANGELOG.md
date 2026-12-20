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
  reports unreferenced media without deleting it. The platform adapter and
  public coordinator export are not implemented yet.
