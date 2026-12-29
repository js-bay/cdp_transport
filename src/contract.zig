//! Standalone transport interface for embedded CDP HTTP/WebSocket servers.

const std = @import("std");

pub const SessionId = u64;
pub const EventKind = enum(u8) { session_opened, session_closed, message };

/// `payload` is borrowed and only valid until `EventHandler` returns.
pub const Event = struct { kind: EventKind, session_id: SessionId, payload: []const u8 };
pub const EventHandler = *const fn (ctx: ?*anyopaque, event: Event) void;
pub const DiscoveryTarget = struct { title: []const u8, kind: []const u8, url: []const u8, id: []const u8 };

/// Metadata served from `/json/version`. Borrowed slices must outlive the transport.
pub const VersionInfo = struct {
    browser: []const u8 = "cdp_transport/0.1",
    protocol_version: []const u8 = "1.3",
    v8_version: []const u8 = "0",
    webkit_version: []const u8 = "0",
    user_agent: []const u8 = "cdp_transport",
};

pub const TransportInterface = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// The host takes shutdown ownership before calling this, including on failure. Outside an active transport callback (`EventHandler` or delivery observer), `deinit` must quiesce callbacks and threads before returning; when called re-entrantly from inside an active callback on this transport, `deinit` signals shutdown and returns while deferred teardown completes after all callbacks unwind.
        start: *const fn (ctx: *anyopaque, event_ctx: ?*anyopaque, handler: EventHandler) anyerror!void,
        /// Outside an active transport callback, blocks until all owned threads, sockets, and active callbacks have finished and frees the transport. Re-entrant calls from inside an active transport callback signal shutdown and defer release until all callbacks unwind.
        deinit: *const fn (ctx: *anyopaque) void,
        /// Consume or copy `text` before returning.
        send_text: *const fn (ctx: *anyopaque, session: SessionId, text: []const u8) bool,
        /// Consume or copy `text` before returning.
        broadcast_text: *const fn (ctx: *anyopaque, text: []const u8) void,
        close_session: *const fn (ctx: *anyopaque, session: SessionId) void,
        set_discovery_target: ?*const fn (ctx: *anyopaque, target: DiscoveryTarget) void = null,
        bound_port: ?*const fn (ctx: *anyopaque) u16 = null,
        max_message_bytes: ?*const fn (ctx: *anyopaque) usize = null,
        max_backlog_bytes: ?*const fn (ctx: *anyopaque) usize = null,
        /// An accepted nonzero token is reported to the delivery observer exactly once upon wire delivery, write failure, or frame drop on session close. Not invoked after transport deinit has started or within re-entrant teardown callbacks. Token zero does not request a delivery callback.
        send_text_tracked: ?*const fn (ctx: *anyopaque, session: SessionId, text: []const u8, token: u64) bool = null,
        /// Setting the observer to null waits for all currently running callbacks on other threads to return, except when called from inside a delivery observer callback for this transport itself.
        set_delivery_observer: ?*const fn (ctx: *anyopaque, observer_ctx: ?*anyopaque, observer: ?*const fn (?*anyopaque, SessionId, u64) void) void = null,
    };

    pub fn start(self: *TransportInterface, event_ctx: ?*anyopaque, handler: EventHandler) !void {
        return self.vtable.start(self.ctx, event_ctx, handler);
    }
    /// Outside an active transport callback, waits for all owned threads, sockets, and callbacks before releasing resources. When called re-entrantly from inside an active callback on this transport, initiates shutdown and defers release until all callbacks unwind.
    pub fn deinit(self: *TransportInterface) void {
        self.vtable.deinit(self.ctx);
    }
    pub fn sendText(self: *TransportInterface, session: SessionId, text: []const u8) bool {
        return self.vtable.send_text(self.ctx, session, text);
    }
    /// Sends `text` with optional delivery tracking. When `token != 0`, returns `false` if the transport does not support tracked delivery instead of falling back to an untracked send.
    pub fn sendTrackedText(self: *TransportInterface, session: SessionId, text: []const u8, token: u64) bool {
        if (token != 0) {
            if (!self.supportsTrackedDelivery()) return false;
            return self.vtable.send_text_tracked.?(self.ctx, session, text, token);
        }
        return self.sendText(session, text);
    }
    pub fn supportsTrackedDelivery(self: *TransportInterface) bool {
        return self.vtable.send_text_tracked != null and self.vtable.set_delivery_observer != null;
    }
    pub fn broadcastText(self: *TransportInterface, text: []const u8) void {
        self.vtable.broadcast_text(self.ctx, text);
    }
    pub fn closeSession(self: *TransportInterface, session: SessionId) void {
        self.vtable.close_session(self.ctx, session);
    }
    pub fn setDiscoveryTarget(self: *TransportInterface, target: DiscoveryTarget) void {
        if (self.vtable.set_discovery_target) |f| f(self.ctx, target);
    }
    pub fn boundPort(self: *TransportInterface) u16 {
        return if (self.vtable.bound_port) |f| f(self.ctx) else 0;
    }
    pub const default_max_message_bytes: usize = 64 * 1024 * 1024;
    pub fn maxMessageBytes(self: *TransportInterface) usize {
        return if (self.vtable.max_message_bytes) |f| f(self.ctx) else default_max_message_bytes;
    }
    pub const default_max_backlog_bytes: usize = 8 * 1024 * 1024;
    pub fn maxBacklogBytes(self: *TransportInterface) usize {
        return if (self.vtable.max_backlog_bytes) |f| f(self.ctx) else default_max_backlog_bytes;
    }
    pub fn setDeliveryObserver(self: *TransportInterface, observer_ctx: ?*anyopaque, observer: ?*const fn (?*anyopaque, SessionId, u64) void) void {
        if (self.vtable.set_delivery_observer) |f| f(self.ctx, observer_ctx, observer);
    }
};
