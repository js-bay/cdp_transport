//! Fuzz tests for cdp_transport HTTP upgrade, percent codec, and WebSocket frame parsers.

const std = @import("std");
const transport = @import("cdp_transport");
const wire_parse = transport.wire_parse;

fn fuzzHttpParse(_: void, smith: *std.testing.Smith) !void {
    var buf: [1024]u8 = undefined;
    const len = smith.slice(&buf);
    const parsed = wire_parse.parseHttpRequest(buf[0..len]);
    if (parsed.status == .ok and parsed.ws_key != null) {
        try std.testing.expect(parsed.ws_key.?.len <= len);
    }
}

fn fuzzFrameHeaderParse(_: void, smith: *std.testing.Smith) !void {
    var buf: [32]u8 = undefined;
    const len = smith.slice(&buf);
    const max_bytes: usize = 64 * 1024;
    switch (wire_parse.parseClientFrameHeader(buf[0..len], max_bytes)) {
        .incomplete => {},
        .close => {},
        .ok => |hdr| {
            try std.testing.expect(hdr.payload_len <= max_bytes);
            try std.testing.expect(hdr.header_len >= 6 and hdr.header_len <= 14);
            try std.testing.expect(hdr.header_len <= len);
            if (hdr.opcode >= 0x8) {
                try std.testing.expect(hdr.fin);
                try std.testing.expect(hdr.payload_len <= 125);
            }
        },
    }
}

fn isHexDigit(c: u8) bool {
    return (c >= '0' and c <= '9') or (c >= 'A' and c <= 'F') or (c >= 'a' and c <= 'f');
}

fn hasInvalidPercentEscape(bytes: []const u8) bool {
    var i: usize = 0;
    while (i < bytes.len) {
        if (bytes[i] == '%') {
            if (i + 2 >= bytes.len) return true;
            if (!isHexDigit(bytes[i + 1]) or !isHexDigit(bytes[i + 2])) return true;
            i += 3;
        } else {
            i += 1;
        }
    }
    return false;
}

fn fuzzPercentCodec(_: void, smith: *std.testing.Smith) !void {
    const allocator = std.testing.allocator;
    var buf: [256]u8 = undefined;
    const len = smith.slice(&buf);
    const raw = buf[0..len];

    const encoded = try wire_parse.percentEncodePathSegment(allocator, raw);
    defer allocator.free(encoded);
    const decoded = try wire_parse.percentDecode(allocator, encoded);
    defer if (decoded.owned) allocator.free(decoded.bytes);
    try std.testing.expectEqualSlices(u8, raw, decoded.bytes);

    if (wire_parse.percentDecode(allocator, raw)) |direct| {
        defer if (direct.owned) allocator.free(direct.bytes);
        try std.testing.expect(!hasInvalidPercentEscape(raw));
    } else |err| switch (err) {
        error.InvalidEscape => try std.testing.expect(hasInvalidPercentEscape(raw)),
        else => return err,
    }
}

fn fuzzFragmentSequence(_: void, smith: *std.testing.Smith) !void {
    var buf: [256]u8 = undefined;
    const len = smith.slice(&buf);
    const input = buf[0..len];
    const max_bytes: usize = 256;

    // Direct state-machine sequence fuzzing, including large/overflowing payload lengths.
    var frag: wire_parse.FragmentState = .{};
    var pos: usize = 0;
    while (pos + 2 <= input.len) {
        const b0 = input[pos];
        const b1 = input[pos + 1];
        pos += 2;

        const fin = (b0 & 0x80) != 0;
        const opcode: u4 = @truncate(b0 & 0x0F);
        const len_tag = b1 & 0x7F;
        var payload_len: usize = len_tag;
        if (len_tag == 126) {
            if (pos + 2 > input.len) break;
            payload_len = std.mem.readInt(u16, input[pos..][0..2], .big);
            pos += 2;
        } else if (len_tag == 127) {
            if (pos + 8 > input.len) break;
            const raw_len = std.mem.readInt(u64, input[pos..][0..8], .big);
            payload_len = std.math.cast(usize, raw_len) orelse std.math.maxInt(usize);
            pos += 8;
        }

        const outcome = frag.step(fin, opcode, payload_len, max_bytes);
        if (frag.active) {
            try std.testing.expect(frag.accumulated_len <= max_bytes);
        } else {
            try std.testing.expectEqual(@as(usize, 0), frag.accumulated_len);
        }
        switch (outcome) {
            .close_normal, .close_protocol_error, .close_unsupported, .close_too_large => break,
            else => {},
        }
    }

    // Coupled header + fragment parser pass over the same bytes.
    var hdr_frag: wire_parse.FragmentState = .{};
    var hpos: usize = 0;
    while (hpos < input.len) {
        switch (wire_parse.parseClientFrameHeader(input[hpos..], max_bytes)) {
            .incomplete, .close => break,
            .ok => |hdr| {
                const outcome = hdr_frag.step(hdr.fin, hdr.opcode, hdr.payload_len, max_bytes);
                if (hdr_frag.active) {
                    try std.testing.expect(hdr_frag.accumulated_len <= max_bytes);
                } else {
                    try std.testing.expectEqual(@as(usize, 0), hdr_frag.accumulated_len);
                }
                switch (outcome) {
                    .close_normal, .close_protocol_error, .close_unsupported, .close_too_large => break,
                    else => {},
                }
                hpos += hdr.header_len;
            },
        }
    }
}

fn seed(comptime body: []const u8) []const u8 {
    const Storage = struct {
        const bytes = std.mem.toBytes(std.mem.nativeToLittle(u32, @as(u32, body.len))) ++ body[0..body.len].*;
    };
    return &Storage.bytes;
}

test "fuzz cdp_transport: HTTP request parser handles malformed upgrades" {
    try std.testing.fuzz({}, fuzzHttpParse, .{
        .corpus = &.{
            seed(""),
            seed("GET /json HTTP/1.1\r\nHost: localhost\r\n\r\n"),
            seed("GET /id HTTP/1.1\r\nUpgrade: websocket\r\nSec-WebSocket-Key: abc==\r\n\r\n"),
            seed("POST / HTTP/1.1\r\n\r\n"),
            seed("GET\r\n\r\n"),
        },
    });
}

test "fuzz cdp_transport: WebSocket frame header parser enforces RFC 6455 bounds" {
    try std.testing.fuzz({}, fuzzFrameHeaderParse, .{
        .corpus = &.{
            seed(""),
            seed("\x81\x80\x12\x34\x56\x78"),
            seed("\x81\xfe\x01\x00\x12\x34\x56\x78"),
            seed("\x81\xff\xff\xff\xff\xff\xff\xff\xff\xff\x12\x34\x56\x78"),
            seed("\x08\x80\x12\x34\x56\x78"),
            seed("\x81\x00"),
        },
    });
}

test "fuzz cdp_transport: percent codec round-trip and malformed escapes" {
    try std.testing.fuzz({}, fuzzPercentCodec, .{
        .corpus = &.{
            seed(""),
            seed("plain-target_1.0~ok"),
            seed("target /1?a=b%c"),
            seed("%"),
            seed("%2"),
            seed("%ZZ"),
            seed("%0G%g0"),
            seed("\x00\xff%2f%2F"),
        },
    });
}

test "fuzz cdp_transport: fragmented WebSocket frame sequence parser" {
    try std.testing.fuzz({}, fuzzFragmentSequence, .{
        .corpus = &.{
            seed(""),
            // non-fin text(10), ping(5), cont(10), fin cont(10)
            seed("\x01\x0a\x89\x05\x00\x0a\x80\x0a"),
            // unexpected continuation
            seed("\x80\x01"),
            // nested text frame during active fragmentation
            seed("\x01\x03\x81\x03"),
            // fragmented control frame
            seed("\x09\x01"),
            // cumulative overflow via u64 max payload length
            seed("\x01\x7f\x00\x00\x00\x00\x00\x00\x00\x80\x80\x7f\xff\xff\xff\xff\xff\xff\xff\xff"),
            // valid masked header sequence for coupled header+fragment loop
            seed("\x01\x80\x01\x02\x03\x04\x89\x80\x01\x02\x03\x04\x80\x80\x01\x02\x03\x04"),
        },
    });
}
