# Repository Guidelines

- Keep this package engine-independent and focused on loopback CDP HTTP discovery, WebSocket framing, backpressure, tracked delivery, and quiescing shutdown.
- Do not add JavaScript-engine dependencies or domain-specific CDP command handling.
- Format all Zig sources, examples, and manifests with `zig fmt` and verify `zig build test-fmt` and `zig build test --summary all` before committing.
- Keep `TMPDIR`, `ZIG_GLOBAL_CACHE_DIR`, and `--cache-dir` on an external disk when building locally.
