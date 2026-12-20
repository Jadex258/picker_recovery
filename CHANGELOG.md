## 0.1.0

- Initial package scaffold and continuous integration.
- Public domain models for pick contexts with bounded JSON metadata, candidate
  contexts and outcomes, recovered durable media, and normal pick results.
- Internal versioned recovery journal with atomic file-backed persistence, a
  last known valid generation, strict schema validation and explicit degraded
  state handling. The recovery coordinator is not implemented yet.
