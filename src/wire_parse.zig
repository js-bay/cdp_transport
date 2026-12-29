//! Pure slice-based HTTP upgrade and WebSocket frame header parsers for cdp_transport.

const std = @import("std");

pub const HttpParseStatus = enum {
    bad_request,
    method_not_get,
    ok,
};

pub const HttpRequest = struct {
    status: HttpParseStatus,
    path: []const u8 = "",
    upgrade_ws: bool = false,
    ws_key: ?[]const u8 = null,
};

/// Parse a buffered HTTP/1.1 request terminated by `\r\n\r\n` into method check, target path, and WebSocket upgrade metadata.
pub fn parseHttpRequest(req: []const u8) HttpRequest {
    const line_end = std.mem.indexOf(u8, req, "\r\n") orelse return .{ .status = .bad_request };
    const req_line = req[0..line_end];

    var it = std.mem.splitScalar(u8, req_line, ' ');
    const method = it.next() orelse return .{ .status = .bad_request };
    const path = it.next() orelse return .{ .status = .bad_request };
    if (!std.mem.eql(u8, method, "GET")) return .{ .status = .method_not_get };

    const headers_start = line_end + 2;
    const headers_end = std.mem.indexOf(u8, req, "\r\n\r\n") orelse return .{ .status = .bad_request };
    const headers_slice = if (headers_start <= headers_end) req[headers_start..headers_end] else "";

    var ws_key: ?[]const u8 = null;
    var upgrade_ws = false;
    var hit = std.mem.splitSequence(u8, headers_slice, "\r\n");
    while (hit.next()) |hline| {
        if (hline.len == 0) continue;
        const colon = std.mem.indexOfScalar(u8, hline, ':') orelse continue;
        const name = std.mem.trim(u8, hline[0..colon], " \t");
        const val = std.mem.trim(u8, hline[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "Upgrade") and std.ascii.eqlIgnoreCase(val, "websocket")) {
            upgrade_ws = true;
        } else if (std.ascii.eqlIgnoreCase(name, "Sec-WebSocket-Key")) {
            ws_key = val;
        }
    }

    return .{
        .status = .ok,
        .path = path,
        .upgrade_ws = upgrade_ws,
        .ws_key = ws_key,
    };
}

pub const FrameHeaderError = enum(u16) {
    too_large = 1009,
    protocol_error = 1002,
};

pub const FrameHeader = struct {
    fin: bool,
    opcode: u4,
    payload_len: usize,
    mask_key: [4]u8,
    header_len: usize,
};

pub const FrameHeaderOutcome = union(enum) {
    incomplete,
    close: FrameHeaderError,
    ok: FrameHeader,
};

/// Decode a masked client-to-server WebSocket frame header per RFC 6455 without socket I/O.
pub fn parseClientFrameHeader(buf: []const u8, max_message_bytes: usize) FrameHeaderOutcome {
    if (buf.len < 2) return .incomplete;
    const b0 = buf[0];
    const b1 = buf[1];
    const fin = (b0 & 0x80) != 0;
    const opcode: u4 = @truncate(b0 & 0x0F);
    const masked = (b1 & 0x80) != 0;
    var payload_len: u64 = b1 & 0x7F;
    var offset: usize = 2;

    if (payload_len == 126) {
        if (buf.len < offset + 2) return .incomplete;
        payload_len = std.mem.readInt(u16, buf[offset..][0..2], .big);
        offset += 2;
    } else if (payload_len == 127) {
        if (buf.len < offset + 8) return .incomplete;
        payload_len = std.mem.readInt(u64, buf[offset..][0..8], .big);
        offset += 8;
    }

    if (payload_len > max_message_bytes or payload_len > std.math.maxInt(usize)) {
        return .{ .close = .too_large };
    }
    if (opcode >= 0x8 and (!fin or payload_len > 125)) {
        return .{ .close = .protocol_error };
    }
    if (!masked) {
        return .{ .close = .protocol_error };
    }
    if (buf.len < offset + 4) return .incomplete;

    return .{ .ok = .{
        .fin = fin,
        .opcode = opcode,
        .payload_len = @as(usize, @intCast(payload_len)),
        .mask_key = buf[offset..][0..4].*,
        .header_len = offset + 4,
    } };
}

pub const FragmentStep = enum {
    start_message,
    append_fragment,
    finish_message,
    single_text,
    pong,
    ignore,
    close_normal,
    close_protocol_error,
    close_unsupported,
    close_too_large,
};

/// Pure RFC 6455 text fragmentation state machine with saturating cumulative size tracking.
pub const FragmentState = struct {
    active: bool = false,
    accumulated_len: usize = 0,

    pub fn step(self: *FragmentState, fin: bool, opcode: u4, payload_len: usize, max_message_bytes: usize) FragmentStep {
        if (opcode >= 0x8 and (!fin or payload_len > 125)) {
            return .close_protocol_error;
        }
        return switch (opcode) {
            0x0 => {
                if (!self.active) return .close_protocol_error;
                if (payload_len > max_message_bytes -| self.accumulated_len) {
                    return .close_too_large;
                }
                self.accumulated_len += payload_len;
                if (fin) {
                    self.active = false;
                    self.accumulated_len = 0;
                    return .finish_message;
                }
                return .append_fragment;
            },
            0x1 => {
                if (self.active) return .close_protocol_error;
                if (payload_len > max_message_bytes) return .close_too_large;
                if (fin) return .single_text;
                self.active = true;
                self.accumulated_len = payload_len;
                return .start_message;
            },
            0x2 => if (self.active) .close_protocol_error else .close_unsupported,
            0x8 => .close_normal,
            0x9 => .pong,
            0xA => .ignore,
            else => .close_unsupported,
        };
    }
};

fn isRfc3986Unreserved(c: u8) bool {
    return (c >= 'A' and c <= 'Z') or
        (c >= 'a' and c <= 'z') or
        (c >= '0' and c <= '9') or
        c == '-' or c == '.' or c == '_' or c == '~';
}

fn hexDigitUpper(n: u8) u8 {
    return if (n < 10) '0' + n else 'A' + (n - 10);
}

fn hexValue(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    return null;
}

pub const DecodedSegment = struct {
    bytes: []const u8,
    owned: bool,
};

/// Percent-encode a URI path segment according to RFC 3986 unreserved characters.
pub fn percentEncodePathSegment(allocator: std.mem.Allocator, raw: []const u8) ![]u8 {
    var extra: usize = 0;
    for (raw) |c| {
        if (!isRfc3986Unreserved(c)) extra += 2;
    }
    const out = try allocator.alloc(u8, raw.len + extra);
    var i: usize = 0;
    for (raw) |c| {
        if (isRfc3986Unreserved(c)) {
            out[i] = c;
            i += 1;
        } else {
            out[i] = '%';
            out[i + 1] = hexDigitUpper(c >> 4);
            out[i + 2] = hexDigitUpper(c & 0x0F);
            i += 3;
        }
    }
    return out;
}

/// Percent-decode a URI path segment, rejecting truncated or non-hex escape sequences with `error.InvalidEscape`.
pub fn percentDecode(allocator: std.mem.Allocator, raw: []const u8) !DecodedSegment {
    if (std.mem.indexOfScalar(u8, raw, '%') == null) {
        return .{ .bytes = raw, .owned = false };
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, raw.len);
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '%') {
            if (i + 2 >= raw.len) return error.InvalidEscape;
            const hi = hexValue(raw[i + 1]) orelse return error.InvalidEscape;
            const lo = hexValue(raw[i + 2]) orelse return error.InvalidEscape;
            out.appendAssumeCapacity((hi << 4) | lo);
            i += 3;
        } else {
            out.appendAssumeCapacity(raw[i]);
            i += 1;
        }
    }
    return .{ .bytes = try out.toOwnedSlice(allocator), .owned = true };
}
