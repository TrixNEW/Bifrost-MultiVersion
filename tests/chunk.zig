//! Chunks have no reference to be compared with: go-multiversion forwards the
//! native form. These build native chunks by hand and read the result back the
//! way a 1.16.100 client would.
const std = @import("std");
const mv = @import("multiversion");
const support = @import("support.zig");
const v419 = mv.v419;
const wire = mv.wire;
const blocks = v419.tables.blocks;

const Builder = support.ChunkBuilder;

/// One storage of a 1.16.100 chunk, read back.
const Read = struct {
    bits: u8,
    words: []const u8,
    palette: [16]i32,
    len: u32,

    fn parse(r: *wire.Reader) !Read {
        const header = try r.byte();
        try std.testing.expect(header & 1 == 1);
        const bits = header >> 1;
        // 1.16.100 has no form without indices
        try std.testing.expect(bits != 0);
        const per_word = 32 / @as(usize, bits);
        const words = try r.take((4096 + per_word - 1) / per_word * 4);
        var out: Read = .{ .bits = bits, .words = words, .palette = undefined, .len = @intCast(try r.vi32()) };
        for (0..out.len) |index| out.palette[index] = try r.vi32();
        return out;
    }

    fn at(self: *const Read, index: u32) i32 {
        const per_word = 32 / @as(u32, self.bits);
        const word = std.mem.readInt(u32, self.words[index / per_word * 4 ..][0..4], .little);
        return self.palette[word >> @intCast(index % per_word * self.bits) & ((@as(u32, 1) << @intCast(self.bits)) - 1)];
    }
};

fn cell(x: u32, y: u32, z: u32) u32 {
    return x << 8 | z << 4 | y;
}

fn old(native: u32) i32 {
    return blocks.toOld(native) orelse blocks.old_air;
}

const sign = [_]u8{ 10, 0 } ++
    [_]u8{ 8, 2, 'i', 'd', 4, 'S', 'i', 'g', 'n' } ++
    [_]u8{ 10, 9 } ++ "FrontText".* ++ [_]u8{ 8, 4, 'T', 'e', 'x', 't', 2, 'h', 'i', 0 } ++ [_]u8{0};
const old_sign = [_]u8{ 10, 0 } ++
    [_]u8{ 8, 2, 'i', 'd', 4, 'S', 'i', 'g', 'n' } ++
    [_]u8{ 8, 4, 'T', 'e', 'x', 't', 2, 'h', 'i' } ++ [_]u8{0};

/// A native overworld chunk: sections from 64 below zero up to `top`, all one
/// block except the one at height zero, and none at height one.
fn nativeChunk(gpa: std.mem.Allocator, a: u32, b: u32, hashed: bool) !Builder {
    const id = struct {
        fn of(native: u32, as_hash: bool) i32 {
            return @bitCast(if (as_hash) blocks.hash(native) else native);
        }
    }.of;
    var payload: Builder = .{ .gpa = gpa };
    defer payload.deinit();
    var count: u32 = 0;
    for ([_]i8{ -4, -3, -2, -1, 0, 2 }) |height| {
        try payload.bytes(&.{ 9, if (height == 0) 2 else 1, @bitCast(height) });
        if (height == 0) {
            try payload.paletted(4, &.{ id(blocks.native_air, hashed), id(a, hashed), id(b, hashed) }, &.{ .{ cell(1, 2, 3), 1 }, .{ cell(15, 15, 15), 2 } });
            try payload.paletted(1, &.{ id(blocks.native_air, hashed), id(b, hashed) }, &.{.{ cell(0, 0, 0), 1 }});
        } else try payload.uniform(id(a, hashed));
        count += 1;
    }
    // The sampled section at height 64 inherits desert and a mangrove column from below.
    for (0..24) |index| switch (index) {
        0 => try payload.uniform(1),
        7 => {
            var palette: [4096]i32 = @splat(2);
            palette[4095] = 191;
            try payload.paletted(16, &palette, &.{.{ cell(3, 0, 5), 4095 }});
        },
        else => try payload.byte(0xff),
    };
    try payload.byte(0);
    try payload.bytes(&sign);

    var packet: Builder = .{ .gpa = gpa };
    errdefer packet.deinit();
    try packet.byte(58);
    try packet.vi32(-7);
    try packet.vi32(12);
    try packet.vi32(0);
    try packet.vu32(count);
    try packet.bytes(&.{ 0, 0, 0 });
    try packet.vu32(@intCast(payload.list.items.len));
    try packet.bytes(payload.list.items);
    try packet.byte(0);
    return packet;
}

fn expectChunk(hashed: bool) !void {
    const gpa = std.testing.allocator;
    const a: u32 = 1;
    const b: u32 = blocks.native_count - 1;
    var packet = try nativeChunk(gpa, a, b, hashed);
    defer packet.deinit();

    var sink: support.Sink = try .init(gpa, 1 << 20);
    defer sink.deinit();
    const abi_sink = sink.abiSink();
    const shared: v419.Shared = .{};
    var session: v419.Session = .init(&shared);
    session.blocks.hashed = hashed;
    var stats: mv.translate.Stats = .{};
    try std.testing.expectEqual(mv.translate.Result.handled, v419.fromBackend(&session, &stats, packet.list.items, &abi_sink));
    try std.testing.expectEqual(@as(usize, 1), sink.packets.items.len);

    var r: wire.Reader = .init(sink.bytes(0));
    try std.testing.expectEqual(@as(u32, 58), try r.header());
    try std.testing.expectEqual(@as(i32, -7), try r.vi32());
    try std.testing.expectEqual(@as(i32, 12), try r.vi32());
    // Heights zero to two; what lies below zero does not exist for this client
    try std.testing.expectEqual(@as(u32, 3), try r.vu32());
    try std.testing.expect(!try r.boolean());
    var in: wire.Reader = .init(try r.str());
    try std.testing.expect(r.done());

    try std.testing.expectEqualSlices(u8, &.{ 8, 2 }, try in.take(2));
    const first: Read = try .parse(&in);
    try std.testing.expectEqual(old(a), first.at(cell(1, 2, 3)));
    try std.testing.expectEqual(old(b), first.at(cell(15, 15, 15)));
    try std.testing.expectEqual(@as(i32, blocks.old_air), first.at(cell(0, 0, 0)));
    const second: Read = try .parse(&in);
    try std.testing.expectEqual(old(b), second.at(cell(0, 0, 0)));
    try std.testing.expectEqual(@as(i32, blocks.old_air), second.at(cell(1, 2, 3)));

    // The missing section is filled in with air
    try std.testing.expectEqualSlices(u8, &.{ 8, 1 }, try in.take(2));
    const gap: Read = try .parse(&in);
    try std.testing.expectEqual(@as(i32, blocks.old_air), gap.at(cell(7, 7, 7)));

    try std.testing.expectEqualSlices(u8, &.{ 8, 1 }, try in.take(2));
    const top: Read = try .parse(&in);
    try std.testing.expectEqual(old(a), top.at(cell(7, 7, 7)));

    const biomes = try in.take(256);
    for (biomes, 0..) |biome, index| try std.testing.expectEqual(@as(u8, if (index == 5 << 4 | 3) 6 else 2), biome);
    try std.testing.expectEqual(@as(u8, 0), try in.byte());
    try std.testing.expectEqualSlices(u8, &old_sign, in.rest());
}

test "a native chunk becomes a 1.16.100 chunk" {
    try expectChunk(false);
}

test "a chunk of hashed block IDs becomes a 1.16.100 chunk" {
    try expectChunk(true);
}

test "chunks 1.16.100 cannot be given are refused, not forwarded" {
    const gpa = std.testing.allocator;
    var sink: support.Sink = try .init(gpa, 1 << 20);
    defer sink.deinit();
    const abi_sink = sink.abiSink();
    const shared: v419.Shared = .{};
    var session: v419.Session = .init(&shared);
    var stats: mv.translate.Stats = .{};
    const cases = [_][]const u8{
        // Sections on request
        &.{ 58, 0, 0, 0, 0, 1, 4, 0, 0, 0, 0 },
        // Cached blobs
        &.{ 58, 0, 0, 0, 0, 0, 1, 1, 1, 2, 3, 4, 5, 6, 7, 8, 0, 0 },
        // A palette index past the palette
        &([_]u8{ 58, 0, 0, 0, 1, 0, 0, 0, 0x86, 0x04, 9, 1, 0, 3 } ++ @as([512]u8, @splat(0xff)) ++ [_]u8{ 2, 0 }),
        // An empty payload
        &.{ 58, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    };
    for (cases) |case| {
        sink.reset();
        try std.testing.expectEqual(mv.translate.Result.handled, v419.fromBackend(&session, &stats, case, &abi_sink));
        try std.testing.expectEqual(@as(usize, 0), sink.packets.items.len);
    }
    try std.testing.expectEqual(@as(u64, cases.len), stats.untranslatable);
}

test "a chunk of single-block sections in two layers fits, and a third layer is left out" {
    const gpa = std.testing.allocator;
    for ([_]u8{ 2, 3 }) |layers| {
        var payload: Builder = .{ .gpa = gpa };
        defer payload.deinit();
        for (0..24) |index| {
            try payload.bytes(&.{ 9, layers, @bitCast(@as(i8, @intCast(index)) - 4) });
            for (0..layers) |_| try payload.uniform(1);
        }
        try payload.uniform(1);
        for (1..24) |_| try payload.byte(0xff);
        try payload.byte(0);
        var packet: Builder = .{ .gpa = gpa };
        defer packet.deinit();
        try packet.bytes(&.{ 58, 0, 0, 0, 24, 0, 0, 0 });
        try packet.vu32(@intCast(payload.list.items.len));
        try packet.bytes(payload.list.items);
        try packet.byte(0);

        var sink: support.Sink = try .init(gpa, 1 << 20);
        defer sink.deinit();
        const abi_sink = sink.abiSink();
        const shared: v419.Shared = .{};
        var session: v419.Session = .init(&shared);
        var stats: mv.translate.Stats = .{};
        try std.testing.expectEqual(mv.translate.Result.handled, v419.fromBackend(&session, &stats, packet.list.items, &abi_sink));
        try std.testing.expectEqual(@as(usize, 1), sink.packets.items.len);
        var r: wire.Reader = .init(sink.bytes(0));
        try r.skip(3);
        try std.testing.expectEqual(@as(u32, 16), try r.vu32());
        try r.skip(1);
        var in: wire.Reader = .init(try r.str());
        for (0..16) |_| {
            try std.testing.expectEqualSlices(u8, &.{ 8, 2 }, try in.take(2));
            for (0..2) |_| _ = try Read.parse(&in);
        }
        try std.testing.expectEqual(@as(usize, 256 + 1), in.remaining());
    }
}
