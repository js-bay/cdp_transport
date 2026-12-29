//! Minimal standalone loopback CDP discovery and WebSocket echo server.

const std = @import("std");
const cdp = @import("cdp_transport");
const wake_loop = @import("wake_loop");

fn onEvent(ctx: ?*anyopaque, event: cdp.Event) void {
    const t: *cdp.Transport = @ptrCast(@alignCast(ctx orelse return));
    switch (event.kind) {
        .session_opened => {},
        .session_closed => {},
        .message => _ = t.sendText(event.session_id, event.payload),
    }
}

pub fn main() !void {
    const allocator = std.heap.c_allocator;
    const t = try cdp.Transport.initWithOptions(allocator, 0, .{
        .max_message_bytes = 4 * 1024 * 1024,
        .max_backlog_bytes = 1 * 1024 * 1024,
    });
    defer t.deinit();

    t.setVersionInfo(.{
        .browser = "demo-runtime/0.1",
        .user_agent = "demo-runtime",
    });
    t.setProtocolJson("{\"domains\":[]}");
    t.setDiscoveryTarget(.{
        .title = "demo",
        .kind = "node",
        .url = "file:///demo",
        .id = "demo-target",
    });
    try t.start(t, onEvent);

    std.debug.print(
        "CDP transport listening on http://127.0.0.1:{d}/json/list\n",
        .{t.boundPort()},
    );
    // Keep the smoke-test demo alive briefly before shutting down cleanly.
    // Real hosts block on their application loop or shutdown signal instead.
    wake_loop.sleepMs(100);
}
