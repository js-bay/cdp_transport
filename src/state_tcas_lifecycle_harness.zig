//! state_tcas lifecycle model exploration, TLA+ specification locking, and ITF trace replay harness.
//!
//! Models session x delivery observer x tracked token x re-entrant deinit contracts.
//!
//! Run: `zig build test-state-tcas -Dstate-tcas=true --summary all`
//!
//! Update golden: touch .state_tcas-update-tla && zig build test-state-tcas -Dstate-tcas=true && rm -f .state_tcas-update-tla

const std = @import("std");
const state_tcas = @import("state_tcas");
const transport = @import("cdp_transport");

pub const LifecycleConfig = struct {
    pub const max_sessions: usize = 2;
    pub const max_tokens: usize = 2;
};

pub const LifecycleAct = enum {
    start_transport,
    open_session,
    register_observer,
    clear_observer,
    send_tracked,
    enter_callback,
    deliver_wire,
    deliver_fail,
    drop_on_close,
    close_session,
    request_deinit,
    leave_callback,
    finish_teardown,
};

pub const LifecycleState = enum {
    stopped,
    running,
    in_callback,
    shutting_down,
    destroyed,
};

pub const ProjectedState = struct {
    state: LifecycleState,
    sessions: usize,
    observer_set: bool,
    pending_tokens: usize,
    delivered_tokens: usize,
    deferred_deinit: bool,
    teardown_count: usize,
};

pub const StateKey = struct {
    state: LifecycleState,
    sessions: u8,
    observer_set: bool,
    observer_cleared_outside: bool,
    accepted_tokens: u8,
    pending_tokens: u8,
    delivered_tokens: u8,
    deferred_deinit: bool,
    teardown_count: u8,
};

const Snapshot = struct {
    state: LifecycleState = .stopped,
    sessions: usize = 0,
    observer_set: bool = false,
    observer_cleared_outside: bool = false,
    observer_invoked_after_clear: bool = false,
    accepted_tokens: usize = 0,
    pending_tokens: usize = 0,
    delivered_tokens: usize = 0,
    deferred_deinit: bool = false,
    teardown_count: usize = 0,
    observer_invocations: usize = 0,
};

pub const LifecycleContext = struct {
    supports_tracked: bool = true,
    s: Snapshot = .{},
    stack: [256]Snapshot = undefined,
    sp: usize = 0,
    acts_buf: [16]LifecycleAct = undefined,

    pub fn prepare(self: *@This()) !void {
        const supports_tracked = self.supports_tracked;
        self.* = .{ .supports_tracked = supports_tracked };
    }

    pub fn project(self: *const @This()) ProjectedState {
        return .{
            .state = self.s.state,
            .sessions = self.s.sessions,
            .observer_set = self.s.observer_set,
            .pending_tokens = self.s.pending_tokens,
            .delivered_tokens = self.s.delivered_tokens,
            .deferred_deinit = self.s.deferred_deinit,
            .teardown_count = self.s.teardown_count,
        };
    }

    pub fn key(self: *const @This()) StateKey {
        return .{
            .state = self.s.state,
            .sessions = @intCast(self.s.sessions),
            .observer_set = self.s.observer_set,
            .observer_cleared_outside = self.s.observer_cleared_outside,
            .accepted_tokens = @intCast(self.s.accepted_tokens),
            .pending_tokens = @intCast(self.s.pending_tokens),
            .delivered_tokens = @intCast(self.s.delivered_tokens),
            .deferred_deinit = self.s.deferred_deinit,
            .teardown_count = @intCast(self.s.teardown_count),
        };
    }

    pub fn enabled(self: *@This()) []const LifecycleAct {
        var n: usize = 0;
        const st = self.s.state;

        if (st == .stopped) {
            self.acts_buf[n] = .start_transport;
            n += 1;
        }
        if ((st == .running or st == .in_callback) and !self.s.deferred_deinit and self.s.sessions < LifecycleConfig.max_sessions) {
            self.acts_buf[n] = .open_session;
            n += 1;
        }
        if ((st == .running or st == .in_callback) and !self.s.deferred_deinit and !self.s.observer_set) {
            self.acts_buf[n] = .register_observer;
            n += 1;
        }
        if ((st == .running or st == .in_callback) and self.s.observer_set) {
            self.acts_buf[n] = .clear_observer;
            n += 1;
        }
        if ((st == .running or st == .in_callback) and !self.s.deferred_deinit and self.supports_tracked and self.s.sessions > 0 and self.s.accepted_tokens < LifecycleConfig.max_tokens) {
            self.acts_buf[n] = .send_tracked;
            n += 1;
        }
        if (st == .running and !self.s.deferred_deinit and self.s.sessions > 0) {
            self.acts_buf[n] = .enter_callback;
            n += 1;
        }
        if ((st == .running or st == .in_callback) and self.s.pending_tokens > 0) {
            self.acts_buf[n] = .deliver_wire;
            n += 1;
            self.acts_buf[n] = .deliver_fail;
            n += 1;
        }
        if ((st == .running or st == .in_callback or st == .shutting_down) and self.s.pending_tokens > 0) {
            self.acts_buf[n] = .drop_on_close;
            n += 1;
        }
        if ((st == .running or st == .in_callback or st == .shutting_down) and self.s.sessions > 0) {
            self.acts_buf[n] = .close_session;
            n += 1;
        }
        if ((st == .running or st == .in_callback) and !self.s.deferred_deinit) {
            self.acts_buf[n] = .request_deinit;
            n += 1;
        }
        if (st == .in_callback) {
            self.acts_buf[n] = .leave_callback;
            n += 1;
        }
        if (st == .shutting_down and self.s.sessions == 0 and self.s.pending_tokens == 0 and self.s.teardown_count == 0) {
            self.acts_buf[n] = .finish_teardown;
            n += 1;
        }

        return self.acts_buf[0..n];
    }

    pub fn step(self: *@This(), act: LifecycleAct) !void {
        if (self.sp >= self.stack.len) return error.SnapshotStackOverflow;
        self.stack[self.sp] = self.s;
        self.sp += 1;
        errdefer {
            self.sp -= 1;
            self.s = self.stack[self.sp];
        }

        switch (act) {
            .start_transport => {
                if (self.s.state != .stopped) return error.InvalidState;
                self.s.state = .running;
            },
            .open_session => {
                if ((self.s.state != .running and self.s.state != .in_callback) or self.s.deferred_deinit) {
                    return error.SessionRejectedAfterShutdown;
                }
                if (self.s.sessions >= LifecycleConfig.max_sessions) return error.SessionLimit;
                self.s.sessions += 1;
            },
            .register_observer => {
                if ((self.s.state != .running and self.s.state != .in_callback) or self.s.deferred_deinit) {
                    return error.InvalidState;
                }
                if (self.s.observer_set) return error.ObserverAlreadySet;
                self.s.observer_set = true;
                self.s.observer_cleared_outside = false;
            },
            .clear_observer => {
                if ((self.s.state != .running and self.s.state != .in_callback) or !self.s.observer_set) {
                    return error.InvalidState;
                }
                self.s.observer_set = false;
                if (self.s.state != .in_callback) {
                    self.s.observer_cleared_outside = true;
                }
            },
            .send_tracked => {
                if (!self.supports_tracked) return error.TrackedDeliveryUnsupported;
                if ((self.s.state != .running and self.s.state != .in_callback) or self.s.deferred_deinit) {
                    return error.InvalidState;
                }
                if (self.s.sessions == 0) return error.NoActiveSession;
                if (self.s.accepted_tokens >= LifecycleConfig.max_tokens) return error.TokenLimit;
                self.s.accepted_tokens += 1;
                self.s.pending_tokens += 1;
            },
            .enter_callback => {
                if (self.s.state != .running or self.s.deferred_deinit or self.s.sessions == 0) {
                    return error.InvalidState;
                }
                self.s.state = .in_callback;
            },
            .deliver_wire, .deliver_fail => {
                if (self.s.state != .running and self.s.state != .in_callback) {
                    return error.InvalidState;
                }
                if (self.s.pending_tokens == 0) return error.DoubleDelivery;
                self.s.pending_tokens -= 1;
                self.s.delivered_tokens += 1;
                if (self.s.observer_set and !self.s.deferred_deinit) {
                    if (self.s.observer_cleared_outside) self.s.observer_invoked_after_clear = true;
                    self.s.observer_invocations += 1;
                }
            },
            .drop_on_close => {
                if (self.s.state != .running and self.s.state != .in_callback and self.s.state != .shutting_down) {
                    return error.InvalidState;
                }
                if (self.s.pending_tokens == 0) return error.DoubleDelivery;
                self.s.pending_tokens -= 1;
                self.s.delivered_tokens += 1;
                if (self.s.state != .shutting_down and self.s.observer_set and !self.s.deferred_deinit) {
                    if (self.s.observer_cleared_outside) self.s.observer_invoked_after_clear = true;
                    self.s.observer_invocations += 1;
                }
            },
            .close_session => {
                if (self.s.state != .running and self.s.state != .in_callback and self.s.state != .shutting_down) {
                    return error.InvalidState;
                }
                if (self.s.sessions == 0) return error.NoActiveSession;
                self.s.sessions -= 1;
            },
            .request_deinit => {
                if ((self.s.state != .running and self.s.state != .in_callback) or self.s.deferred_deinit) {
                    return error.DoubleTeardown;
                }
                if (self.s.state == .in_callback) {
                    self.s.deferred_deinit = true;
                } else {
                    self.s.state = .shutting_down;
                }
            },
            .leave_callback => {
                if (self.s.state != .in_callback) return error.InvalidState;
                if (self.s.deferred_deinit) {
                    self.s.deferred_deinit = false;
                    self.s.state = .shutting_down;
                } else {
                    self.s.state = .running;
                }
            },
            .finish_teardown => {
                if (self.s.state != .shutting_down or self.s.sessions != 0 or self.s.pending_tokens != 0) {
                    return error.InvalidState;
                }
                if (self.s.teardown_count != 0) return error.DoubleTeardown;
                self.s.state = .destroyed;
                self.s.observer_set = false;
                self.s.teardown_count = 1;
            },
        }

        try self.checkInvariants();
    }

    pub fn undo(self: *@This(), _: LifecycleAct) void {
        self.sp -= 1;
        self.s = self.stack[self.sp];
    }

    pub fn checkInvariants(self: *const @This()) !void {
        // At most one terminal delivery outcome per accepted nonzero token.
        try std.testing.expectEqual(self.s.accepted_tokens, self.s.pending_tokens + self.s.delivered_tokens);
        try std.testing.expect(self.s.delivered_tokens <= self.s.accepted_tokens);
        // Nonzero token rejected when tracked delivery unsupported.
        if (!self.supports_tracked) {
            try std.testing.expectEqual(@as(usize, 0), self.s.accepted_tokens);
        }
        // No observer invocation after setDeliveryObserver(null) completes outside observer.
        try std.testing.expect(!self.s.observer_invoked_after_clear);
        if (self.s.observer_cleared_outside) {
            try std.testing.expect(!self.s.observer_set);
        }
        // No double teardown.
        try std.testing.expect(self.s.teardown_count <= 1);
        try std.testing.expectEqual(self.s.teardown_count == 1, self.s.state == .destroyed);
        // Re-entrant deinit defers destruction strictly until callback returns.
        if (self.s.deferred_deinit) {
            try std.testing.expectEqual(LifecycleState.in_callback, self.s.state);
            try std.testing.expectEqual(@as(usize, 0), self.s.teardown_count);
        }
    }
};

test "state_tcas tla: lock cdp_transport lifecycle model declarations" {
    try state_tcas.tla.lock(
        std.testing.io,
        std.testing.allocator,
        "formal/cdp_transport_lifecycle_model.tla",
        "cdp_transport_lifecycle_model",
        LifecycleAct,
        LifecycleState,
        LifecycleConfig,
    );
}

test "state_tcas tla: spec extends model and passes syntax validation" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;

    const spec_bytes = try std.Io.Dir.cwd().readFileAlloc(
        io,
        "formal/cdp_transport_lifecycle_spec.tla",
        allocator,
        .limited(1024 * 1024),
    );
    defer allocator.free(spec_bytes);

    try std.testing.expect(state_tcas.tla.checkExtends(spec_bytes, "cdp_transport_lifecycle_model"));
    try state_tcas.tla.validateSpecSyntax(allocator, spec_bytes);
}

test "state_tcas explore: exhaustive dfsKeyed checks all lifecycle invariants" {
    const allocator = std.testing.allocator;

    // Case 1: tracked delivery supported.
    {
        var ctx: LifecycleContext = .{ .supports_tracked = true };
        var stats: state_tcas.explore.Stats = .{};
        var visited = std.AutoHashMap(StateKey, void).init(allocator);
        defer visited.deinit();

        try state_tcas.explore.dfsKeyed(LifecycleAct, StateKey, &ctx, 4096, &stats, &visited);
        try std.testing.expect(stats.visits > 0);
        try std.testing.expect(stats.expansions > 0);
        try ctx.checkInvariants();
    }

    // Case 2: tracked delivery unsupported rejects every nonzero token.
    {
        var ctx: LifecycleContext = .{ .supports_tracked = false };
        var stats: state_tcas.explore.Stats = .{};
        var visited = std.AutoHashMap(StateKey, void).init(allocator);
        defer visited.deinit();

        try state_tcas.explore.dfsKeyed(LifecycleAct, StateKey, &ctx, 4096, &stats, &visited);
        try std.testing.expect(stats.visits > 0);
        try std.testing.expectEqual(@as(usize, 0), ctx.s.accepted_tokens);
        try ctx.checkInvariants();
    }
}

test "state_tcas tla: replay positive lifecycle ITF trace" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;

    const trace_bytes = try std.Io.Dir.cwd().readFileAlloc(
        io,
        "formal/positive_lifecycle_trace.json",
        allocator,
        .limited(1024 * 1024),
    );
    defer allocator.free(trace_bytes);

    var ctx: LifecycleContext = .{};
    const stats = try state_tcas.tla.replayJsonTrace(
        LifecycleAct,
        &ctx,
        allocator,
        trace_bytes,
        null,
    );

    try std.testing.expectEqual(@as(usize, 12), stats.actions_replayed);
    try std.testing.expectEqual(@as(usize, 13), stats.states_verified);
    try std.testing.expectEqual(LifecycleState.destroyed, ctx.project().state);
    try std.testing.expectEqual(@as(usize, 0), ctx.project().pending_tokens);
    try std.testing.expectEqual(@as(usize, 2), ctx.project().delivered_tokens);
    try std.testing.expectEqual(@as(usize, 1), ctx.project().teardown_count);
    try std.testing.expectEqual(@as(usize, 1), ctx.s.observer_invocations);
}

test "state_tcas tla: negative double delivery ITF trace is rejected" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;

    const trace_bytes = try std.Io.Dir.cwd().readFileAlloc(
        io,
        "formal/negative_double_delivery_trace.json",
        allocator,
        .limited(1024 * 1024),
    );
    defer allocator.free(trace_bytes);

    var ctx: LifecycleContext = .{};
    const stats = try state_tcas.tla.replayJsonTraceWithOptions(
        LifecycleAct,
        &ctx,
        allocator,
        trace_bytes,
        null,
        .{
            .expect_rejection = .{
                .at_step = 6,
                .err = error.ActionNotEnabled,
            },
        },
    );

    try std.testing.expectEqual(@as(usize, 5), stats.actions_replayed);
}

test "state_tcas lifecycle: nonzero token rejected when tracked delivery unsupported" {
    // Model check.
    var ctx: LifecycleContext = .{ .supports_tracked = false };
    try ctx.step(.start_transport);
    try ctx.step(.open_session);
    try std.testing.expectError(error.TrackedDeliveryUnsupported, ctx.step(.send_tracked));

    // Real TransportInterface contract check.
    const Stub = struct {
        send_calls: usize = 0,

        fn start(_: *anyopaque, _: ?*anyopaque, _: transport.EventHandler) anyerror!void {}
        fn deinit(_: *anyopaque) void {}
        fn sendText(raw: *anyopaque, _: transport.SessionId, _: []const u8) bool {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.send_calls += 1;
            return true;
        }
        fn broadcastText(_: *anyopaque, _: []const u8) void {}
        fn closeSession(_: *anyopaque, _: transport.SessionId) void {}

        const vtable: transport.TransportInterface.VTable = .{
            .start = start,
            .deinit = deinit,
            .send_text = sendText,
            .broadcast_text = broadcastText,
            .close_session = closeSession,
        };
    };

    var stub: Stub = .{};
    var iface: transport.TransportInterface = .{ .ctx = &stub, .vtable = &Stub.vtable };
    try std.testing.expect(!iface.supportsTrackedDelivery());
    try std.testing.expect(!iface.sendTrackedText(1, "tracked", 7));
    try std.testing.expectEqual(@as(usize, 0), stub.send_calls);
}

test "state_tcas lifecycle: observer cleared outside prevents invocation and deliver_fail completes once" {
    var ctx: LifecycleContext = .{};
    try ctx.step(.start_transport);
    try ctx.step(.register_observer);
    try ctx.step(.open_session);
    try ctx.step(.send_tracked);
    try ctx.step(.clear_observer);
    try std.testing.expect(ctx.s.observer_cleared_outside);
    try ctx.step(.deliver_fail);
    try std.testing.expectEqual(@as(usize, 0), ctx.s.observer_invocations);
    try std.testing.expectError(error.DoubleDelivery, ctx.step(.deliver_wire));
}

test "state_tcas lifecycle: shutdown rejects new sessions and double teardown" {
    var ctx: LifecycleContext = .{};
    try ctx.step(.start_transport);
    try ctx.step(.open_session);
    try ctx.step(.request_deinit);
    try std.testing.expectError(error.SessionRejectedAfterShutdown, ctx.step(.open_session));
    try std.testing.expectError(error.DoubleTeardown, ctx.step(.request_deinit));
    try ctx.step(.close_session);
    try ctx.step(.finish_teardown);
    try std.testing.expectError(error.InvalidState, ctx.step(.finish_teardown));
}

test "state_tcas tla: TraceDiverged rejects mismatched teardown_count" {
    const allocator = std.testing.allocator;
    const divergent =
        \\{
        \\  "vars": ["state", "sessions", "observer_set", "pending_tokens", "delivered_tokens", "deferred_deinit", "teardown_count"],
        \\  "states": [
        \\    { "#meta": { "index": 0 }, "action": "init", "state": "stopped", "sessions": 0, "observer_set": false, "pending_tokens": 0, "delivered_tokens": 0, "deferred_deinit": false, "teardown_count": 2 }
        \\  ]
        \\}
    ;
    var ctx: LifecycleContext = .{};
    try std.testing.expectError(
        error.TraceDiverged,
        state_tcas.tla.replayJsonTrace(LifecycleAct, &ctx, allocator, divergent, null),
    );
}
