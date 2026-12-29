# cdp_transport

A focused, engine-independent Zig (`0.17.0+`) library providing a **loopback HTTP discovery and WebSocket transport for Chrome DevTools Protocol (CDP) servers**.

It is designed for embedding in custom runtimes, language VMs, debuggers, profilers, and tooling that want DevTools connectivity with strict shutdown, backpressure, and delivery-tracking guarantees—without pulling in a JavaScript engine or general-purpose web framework.

Version: `0.1.0`

## Scope

This package handles the **transport layer** only:

- HTTP discovery endpoints (`/json/version`, `/json`, `/json/list`, `/json/protocol`)
- RFC 6455 WebSocket upgrade and text framing
- Configurable message size (`max_message_bytes`) and per-session queue backlog (`max_backlog_bytes`)
- Configurable `/json/version` metadata (`setVersionInfo`) and `/json/protocol` document (`setProtocolJson`)
- Proper JSON escaping for arbitrary-length discovery targets (`title`, `kind`, `url`, `id`)
- Tracked outbound delivery (`sendTrackedText` + `setDeliveryObserver`)
- Quiescing shutdown, including safe re-entrant `deinit()` from inside an event handler
- POSIX and Windows loopback sockets (`portable_socket`)

For general-purpose WebSocket servers, prefer `std.http.Server.respondWebSocket` or a dedicated HTTP/WebSocket library. CDP domain semantics (`Runtime`, `Debugger`, `Profiler`, etc.) belong to your host runtime.

## Supported platforms

| Platform | Socket layer | Sync & clock |
| --- | --- | --- |
| macOS, iOS | POSIX loopback sockets | `wake_loop` (`os_unfair_lock`, Darwin cond) |
| Linux, Android | POSIX loopback sockets | `wake_loop` (`pthread_mutex_t`, futex) |
| OpenHarmony (`-Dohos-sysroot`) | POSIX loopback sockets | `wake_loop` (OHOS SDK pthread, futex) |
| Windows | Winsock2 (`ws2_32`) | `wake_loop` (`SRWLOCK`, `CONDITION_VARIABLE`) |

## Quick start

```zig
const std = @import("std");
const cdp = @import("cdp_transport");

fn onEvent(ctx: ?*anyopaque, event: cdp.Event) void {
    const t: *cdp.Transport = @ptrCast(@alignCast(ctx orelse return));
    switch (event.kind) {
        .session_opened, .session_closed => {},
        .message => _ = t.sendText(event.session_id, event.payload),
    }
}

pub fn main() !void {
    const t = try cdp.Transport.initWithOptions(std.heap.c_allocator, 9222, .{
        .max_message_bytes = 4 * 1024 * 1024,
        .max_backlog_bytes = 1 * 1024 * 1024,
    });
    defer t.deinit();

    t.setVersionInfo(.{ .browser = "my-runtime/1.0", .user_agent = "my-runtime" });
    t.setProtocolJson("{\"domains\":[]}");
    t.setDiscoveryTarget(.{
        .title = "main",
        .kind = "node",
        .url = "file:///app",
        .id = "main-target",
    });
    try t.start(t, onEvent);
    // Keep the process alive until shutdown (signal, event loop, etc.).
    // `examples/echo_server.zig` sleeps briefly and exits as a smoke-test demo.
}
```

See [`examples/echo_server.zig`](examples/echo_server.zig) and [`docs/protocol-lifecycle.md`](docs/protocol-lifecycle.md).

## Build and test

```sh
zig build test --summary all
zig build test-fmt
zig build check-example
zig build check-tests -Dtarget=x86_64-linux-gnu
```

## License

MIT — see [`LICENSE`](LICENSE).
