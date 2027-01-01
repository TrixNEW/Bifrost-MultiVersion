//! Bounds-checked cursors over packet bytes. Nothing here allocates.
const std = @import("std");

pub const Error = error{
    /// The input ended early or held a value no peer would write
    Malformed,
    /// The output did not fit the memory reserved for it
    NoSpace,
    /// The input is sound but uses something the other protocol cannot carry
    Unsupported,
};

/// Low ten bits of a packet header are the ID, the rest name sub-clients.
pub const id_mask: u32 = 0x3ff;
pub const max_nbt_depth = 64;

pub const Reader = struct {
    data: []const u8,
    pos: usize = 0,

    pub fn init(data: []const u8) Reader {
        return .{ .data = data };
    }

    pub fn remaining(self: *const Reader) usize {
        return self.data.len - self.pos;
    }

    pub fn done(self: *const Reader) bool {
        return self.pos == self.data.len;
    }

    pub fn take(self: *Reader, n: usize) Error![]const u8 {
        if (n > self.data.len - self.pos) return error.Malformed;
        const out = self.data[self.pos..][0..n];
        self.pos += n;
        return out;
    }

    pub fn skip(self: *Reader, n: usize) Error!void {
        _ = try self.take(n);
    }

    pub fn rest(self: *Reader) []const u8 {
        const out = self.data[self.pos..];
        self.pos = self.data.len;
        return out;
    }

    /// The bytes read since `start`, a position saved from `pos`.
    pub fn since(self: *const Reader, start: usize) []const u8 {
        return self.data[start..self.pos];
    }

    pub fn byte(self: *Reader) Error!u8 {
        if (self.pos == self.data.len) return error.Malformed;
        defer self.pos += 1;
        return self.data[self.pos];
    }

    pub fn boolean(self: *Reader) Error!bool {
        return try self.byte() != 0;
    }

    pub fn int(self: *Reader, comptime T: type) Error!T {
        const bytes = try self.take(@sizeOf(T));
        return std.mem.readInt(T, bytes[0..@sizeOf(T)], .little);
    }

    pub fn float(self: *Reader) Error!f32 {
        return @bitCast(try self.int(u32));
    }

    pub fn vu32(self: *Reader) Error!u32 {
        var value: u32 = 0;
        var shift: u5 = 0;
        while (shift < 28) : (shift += 7) {
            const b = try self.byte();
            value |= @as(u32, b & 0x7f) << shift;
            if (b & 0x80 == 0) return value;
        }
        const last = try self.byte();
        if (last > 0x0f) return error.Malformed;
        return value | @as(u32, last) << 28;
    }

    pub fn vu64(self: *Reader) Error!u64 {
        var value: u64 = 0;
        var shift: u6 = 0;
        while (shift < 63) : (shift += 7) {
            const b = try self.byte();
            value |= @as(u64, b & 0x7f) << shift;
            if (b & 0x80 == 0) return value;
        }
        const last = try self.byte();
        if (last > 1) return error.Malformed;
        return value | @as(u64, last) << 63;
    }

    pub fn vi32(self: *Reader) Error!i32 {
        const raw = try self.vu32();
        return @bitCast((raw >> 1) ^ (0 -% (raw & 1)));
    }

    pub fn vi64(self: *Reader) Error!i64 {
        const raw = try self.vu64();
        return @bitCast((raw >> 1) ^ (0 -% (raw & 1)));
    }

    pub fn str(self: *Reader) Error![]const u8 {
        return self.take(try self.vu32());
    }

    /// A count that must leave at least `min_each` bytes of input per element,
    /// so a hostile count cannot drive a long loop over a short packet.
    pub fn count(self: *Reader, min_each: usize) Error!u32 {
        const n = try self.vu32();
        if (@as(u64, n) * @max(min_each, 1) > self.remaining()) return error.Malformed;
        return n;
    }

    pub fn header(self: *Reader) Error!u32 {
        return self.vu32();
    }

    /// Skips one NBT value in the network encoding, with its tag and name.
    pub fn skipNbt(self: *Reader) Error!void {
        const tag = try self.byte();
        if (tag == 0) return;
        _ = try self.str();
        try self.skipNbtPayload(tag, 0);
    }

    /// Returns the bytes of one NBT value in the network encoding.
    pub fn nbt(self: *Reader) Error![]const u8 {
        const start = self.pos;
        try self.skipNbt();
        return self.since(start);
    }

    /// Skips the value of one NBT tag in the network encoding.
    pub fn skipNbtPayload(self: *Reader, tag: u8, depth: u32) Error!void {
        if (depth > max_nbt_depth) return error.Malformed;
        switch (tag) {
            1 => try self.skip(1),
            2 => try self.skip(2),
            3 => _ = try self.vi32(),
            4 => _ = try self.vi64(),
            5 => try self.skip(4),
            6 => try self.skip(8),
            7 => try self.skip(try self.nbtLen(1)),
            8 => _ = try self.str(),
            9 => {
                const kind = try self.byte();
                const n = try self.nbtLen(if (kind == 0) 0 else 1);
                if (kind == 0) return;
                for (0..n) |_| try self.skipNbtPayload(kind, depth + 1);
            },
            10 => while (true) {
                const kind = try self.byte();
                if (kind == 0) return;
                _ = try self.str();
                try self.skipNbtPayload(kind, depth + 1);
            },
            11 => for (0..try self.nbtLen(1)) |_| {
                _ = try self.vi32();
            },
            12 => for (0..try self.nbtLen(1)) |_| {
                _ = try self.vi64();
            },
            else => return error.Malformed,
        }
    }

    fn nbtLen(self: *Reader, min_each: usize) Error!usize {
        const n = try self.vi32();
        if (n < 0 or @as(u64, @intCast(n)) * min_each > self.remaining()) return error.Malformed;
        return @intCast(n);
    }

    /// Skips one NBT value in the fixed-width little-endian encoding.
    pub fn skipNbtLe(self: *Reader) Error!void {
        const tag = try self.byte();
        if (tag == 0) return;
        try self.skip(try self.int(u16));
        try self.skipNbtLePayload(tag, 0);
    }

    fn skipNbtLePayload(self: *Reader, tag: u8, depth: u32) Error!void {
        if (depth > max_nbt_depth) return error.Malformed;
        switch (tag) {
            1 => try self.skip(1),
            2 => try self.skip(2),
            3, 5 => try self.skip(4),
            4, 6 => try self.skip(8),
            7 => try self.skip(try self.nbtLeLen(1)),
            8 => try self.skip(try self.int(u16)),
            9 => {
                const kind = try self.byte();
                const n = try self.nbtLeLen(if (kind == 0) 0 else 1);
                if (kind == 0) return;
                for (0..n) |_| try self.skipNbtLePayload(kind, depth + 1);
            },
            10 => while (true) {
                const kind = try self.byte();
                if (kind == 0) return;
                try self.skip(try self.int(u16));
                try self.skipNbtLePayload(kind, depth + 1);
            },
            11 => try self.skip(try self.nbtLeLen(4) * 4),
            12 => try self.skip(try self.nbtLeLen(8) * 8),
            else => return error.Malformed,
        }
    }

    fn nbtLeLen(self: *Reader, min_each: usize) Error!usize {
        const n = try self.int(i32);
        if (n < 0 or @as(u64, @intCast(n)) * min_each > self.remaining()) return error.Malformed;
        return @intCast(n);
    }
};

pub const Writer = struct {
    buf: []u8,
    pos: usize = 0,

    pub fn init(buf: []u8) Writer {
        return .{ .buf = buf };
    }

    pub fn written(self: *const Writer) []u8 {
        return self.buf[0..self.pos];
    }

    pub fn room(self: *Writer, n: usize) Error![]u8 {
        if (n > self.buf.len - self.pos) return error.NoSpace;
        const out = self.buf[self.pos..][0..n];
        self.pos += n;
        return out;
    }

    pub fn raw(self: *Writer, bytes: []const u8) Error!void {
        @memcpy(try self.room(bytes.len), bytes);
    }

    pub fn byte(self: *Writer, value: u8) Error!void {
        if (self.pos == self.buf.len) return error.NoSpace;
        self.buf[self.pos] = value;
        self.pos += 1;
    }

    pub fn boolean(self: *Writer, value: bool) Error!void {
        try self.byte(@intFromBool(value));
    }

    pub fn int(self: *Writer, comptime T: type, value: T) Error!void {
        std.mem.writeInt(T, (try self.room(@sizeOf(T)))[0..@sizeOf(T)], value, .little);
    }

    pub fn float(self: *Writer, value: f32) Error!void {
        try self.int(u32, @bitCast(value));
    }

    pub fn vu32(self: *Writer, value: u32) Error!void {
        var v = value;
        while (v >= 0x80) : (v >>= 7) try self.byte(@as(u8, @truncate(v)) | 0x80);
        try self.byte(@truncate(v));
    }

    pub fn vu64(self: *Writer, value: u64) Error!void {
        var v = value;
        while (v >= 0x80) : (v >>= 7) try self.byte(@as(u8, @truncate(v)) | 0x80);
        try self.byte(@truncate(v));
    }

    pub fn vi32(self: *Writer, value: i32) Error!void {
        const v: u32 = @bitCast(value);
        try self.vu32((v << 1) ^ @as(u32, @bitCast(value >> 31)));
    }

    pub fn vi64(self: *Writer, value: i64) Error!void {
        const v: u64 = @bitCast(value);
        try self.vu64((v << 1) ^ @as(u64, @bitCast(value >> 63)));
    }

    pub fn str(self: *Writer, value: []const u8) Error!void {
        try self.vu32(@intCast(value.len));
        try self.raw(value);
    }
};

/// A reader and a writer moved together: every method reads one field, writes
/// it unchanged and returns it, so a translation only spells out what differs.
pub const Pipe = struct {
    r: *Reader,
    w: *Writer,

    pub fn bytes(self: Pipe, n: usize) Error![]const u8 {
        const value = try self.r.take(n);
        try self.w.raw(value);
        return value;
    }

    pub fn rest(self: Pipe) Error!void {
        try self.w.raw(self.r.rest());
    }

    pub fn byte(self: Pipe) Error!u8 {
        const value = try self.r.byte();
        try self.w.byte(value);
        return value;
    }

    pub fn boolean(self: Pipe) Error!bool {
        return try self.byte() != 0;
    }

    pub fn int(self: Pipe, comptime T: type) Error!T {
        const value = try self.r.int(T);
        try self.w.int(T, value);
        return value;
    }

    /// Variable-length integers are copied byte for byte, so an unusual
    /// encoding from the peer reaches the other side as it was sent.
    pub fn vu32(self: Pipe) Error!u32 {
        const start = self.r.pos;
        const value = try self.r.vu32();
        try self.w.raw(self.r.since(start));
        return value;
    }

    pub fn vi32(self: Pipe) Error!i32 {
        const start = self.r.pos;
        const value = try self.r.vi32();
        try self.w.raw(self.r.since(start));
        return value;
    }

    pub fn vu64(self: Pipe) Error!u64 {
        const start = self.r.pos;
        const value = try self.r.vu64();
        try self.w.raw(self.r.since(start));
        return value;
    }

    pub fn vi64(self: Pipe) Error!i64 {
        const start = self.r.pos;
        const value = try self.r.vi64();
        try self.w.raw(self.r.since(start));
        return value;
    }

    pub fn str(self: Pipe) Error![]const u8 {
        const start = self.r.pos;
        const value = try self.r.str();
        try self.w.raw(self.r.since(start));
        return value;
    }

    pub fn nbt(self: Pipe) Error!void {
        try self.w.raw(try self.r.nbt());
    }

    /// Copies what was read since `start`.
    pub fn flush(self: Pipe, start: usize) Error!void {
        try self.w.raw(self.r.since(start));
    }
};

const testing = std.testing;

test "variable-length integers round trip at their edges" {
    var buf: [32]u8 = undefined;
    inline for (.{ 0, 1, 127, 128, 300, std.math.maxInt(u32) }) |value| {
        var w: Writer = .init(&buf);
        try w.vu32(value);
        var r: Reader = .init(w.written());
        try testing.expectEqual(@as(u32, value), try r.vu32());
        try testing.expect(r.done());
    }
    inline for (.{ 0, -1, 1, std.math.minInt(i32), std.math.maxInt(i32) }) |value| {
        var w: Writer = .init(&buf);
        try w.vi32(value);
        var r: Reader = .init(w.written());
        try testing.expectEqual(@as(i32, value), try r.vi32());
    }
    inline for (.{ 0, -1, std.math.minInt(i64), std.math.maxInt(i64) }) |value| {
        var w: Writer = .init(&buf);
        try w.vi64(value);
        var r: Reader = .init(w.written());
        try testing.expectEqual(@as(i64, value), try r.vi64());
    }
}

test "overlong and truncated input is refused" {
    var r: Reader = .init(&.{ 0x80, 0x80, 0x80, 0x80, 0x80, 0x01 });
    try testing.expectError(error.Malformed, r.vu32());
    r = .init(&.{ 0x80, 0x80, 0x80, 0x80, 0x10 });
    try testing.expectError(error.Malformed, r.vu32());
    r = .init(&.{ 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 2 });
    try testing.expectError(error.Malformed, r.vu64());
    r = .init(&.{0x80});
    try testing.expectError(error.Malformed, r.vu32());
    r = .init(&.{ 0x05, 'a' });
    try testing.expectError(error.Malformed, r.str());
    r = .init(&.{ 0xff, 0xff, 0xff, 0xff, 0x0f });
    try testing.expectError(error.Malformed, r.count(1));
}

test "deeply nested NBT is refused instead of overflowing the stack" {
    var bytes: [4 + 2 * 200]u8 = undefined;
    bytes[0] = 9;
    bytes[1] = 0;
    var i: usize = 2;
    while (i + 2 <= bytes.len) : (i += 2) {
        bytes[i] = 9;
        bytes[i + 1] = 2;
    }
    var r: Reader = .init(&bytes);
    try testing.expectError(error.Malformed, r.skipNbt());
}

test "a writer never writes past its buffer" {
    var buf: [2]u8 = undefined;
    var w: Writer = .init(&buf);
    try testing.expectError(error.NoSpace, w.str("abc"));
    try testing.expectError(error.NoSpace, w.int(u32, 1));
}
