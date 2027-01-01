//! What depends on more than one packet: things a 1.16.100 client reports in
//! packets of their own and a native one inside its input packet.
const std = @import("std");
const mv = @import("multiversion");
const support = @import("support.zig");
const v419 = mv.v419;
const wire = mv.wire;
const testing = std.testing;

const Play = struct {
    sink: support.Sink,
    session: v419.Session,
    stats: mv.translate.Stats = .{},
    buf: [512]u8 = undefined,

    const shared: v419.Shared = .{};

    fn init() !Play {
        return .{ .sink = try .init(testing.allocator, 1 << 16), .session = .init(&shared) };
    }

    fn client(self: *Play, w: *const wire.Writer) ![]const u8 {
        self.sink.reset();
        const sink = self.sink.abiSink();
        try testing.expectEqual(mv.translate.Result.handled, v419.fromPlayer(&self.session, &self.stats, w.written(), &sink));
        return if (self.sink.packets.items.len == 0) "" else self.sink.bytes(0);
    }

    fn start(self: *Play, id: u32) !wire.Writer {
        var w: wire.Writer = .init(&self.buf);
        try w.vu32(id);
        return w;
    }

    fn settings(self: *Play, flags: u32) !void {
        var w = try self.start(55);
        try w.vu32(flags);
        for (0..4) |_| try w.vu32(0);
        try w.int(i64, 5);
        try testing.expectEqualStrings("", try self.client(&w));
    }

    fn action(self: *Play, kind: i32) ![]const u8 {
        var w = try self.start(36);
        try w.vu64(5);
        try w.vi32(kind);
        try w.vi32(3);
        try w.vu32(64);
        try w.vi32(-3);
        try w.vi32(1);
        return self.client(&w);
    }

    /// Sends an input packet with these flags and returns the native ones.
    fn input(self: *Play, flags: u64) !u64 {
        var w = try self.start(144);
        try w.raw(&@as([32]u8, @splat(0)));
        try w.vu64(flags);
        try w.vu32(1);
        try w.vu32(0);
        try w.vu64(7);
        try w.raw(&@as([12]u8, @splat(0)));
        var r: wire.Reader = .init(try self.client(&w));
        try testing.expectEqual(@as(u32, 144), try r.header());
        try r.skip(32);
        var native: u64 = 0;
        for (0..try r.vu32()) |_| native |= @as(u64, 1) << @intCast(try r.vi32());
        return native;
    }
};

test "starting to fly reaches the server once, in the input packet" {
    var play: Play = try .init();
    defer play.sink.deinit();
    play.session.own_id = 5;
    const start_flying = 1 << 42;
    const stop_flying = 1 << 43;
    try play.settings(0x20);
    try testing.expectEqual(@as(u64, 0), try play.input(0));
    try play.settings(0x260);
    try play.settings(0x260);
    try testing.expectEqual(@as(u64, start_flying | 1), try play.input(1));
    try testing.expectEqual(@as(u64, 1), try play.input(1));
    // Up and down again within one tick is down
    try play.settings(0x60);
    try testing.expectEqual(@as(u64, stop_flying), try play.input(0));

    // The server lifts the player: nothing for the client to report after
    play.session.flying = true;
    try play.settings(0x260);
    try testing.expectEqual(@as(u64, 0), try play.input(0));
}

test "what the client does between two inputs rides in the second" {
    var play: Play = try .init();
    defer play.sink.deinit();
    for ([_]i32{ 9, 8 }) |kind| try testing.expectEqualStrings("", try play.action(kind));
    try testing.expectEqual(@as(u64, 1 << 25 | 1 << 31), try play.input(0));
    try testing.expectEqual(@as(u64, 0), try play.input(0));

    // Breaking a block goes its own way unless the server wants it inside
    try testing.expect((try play.action(0)).len != 0);
    play.session.input_carries_breaking = true;
    for (0..100) |_| try testing.expectEqualStrings("", try play.action(18));
    try testing.expectEqual(@as(u64, 1 << 35), try play.input(0));
    try testing.expectEqual(@as(u64, 0), try play.input(0));
}

test "a block broken by using an item is broken by the next input" {
    var play: Play = try .init();
    defer play.sink.deinit();
    const Use = struct {
        fn send(p: *Play, action: u32) ![]const u8 {
            var w = try p.start(30);
            try w.vi32(0);
            try w.vu32(2);
            try w.boolean(false);
            try w.vu32(0);
            try w.vu32(action);
            try w.vi32(3);
            try w.vu32(64);
            try w.vi32(-3);
            try w.vi32(1);
            try w.vi32(0);
            try w.vi32(0);
            try w.raw(&@as([24]u8, @splat(0)));
            try w.vu32(v419.tables.blocks.old_air);
            return p.client(&w);
        }
    };
    // A server that breaks blocks by transaction gets the transaction
    try testing.expect((try Use.send(&play, 2)).len != 0);
    play.session.input_carries_breaking = true;
    try testing.expect((try Use.send(&play, 0)).len != 0);
    try testing.expectEqualStrings("", try play.action(0));
    try testing.expectEqualStrings("", try Use.send(&play, 2));
    try testing.expectEqual(@as(u64, 1 << 35), try play.input(0));
    // Both steps, in order, with their block: what follows the fixed fields
    var steps: [32]u8 = undefined;
    var w: wire.Writer = .init(&steps);
    try w.boolean(true);
    try w.vu32(2);
    for ([_]i32{ 0, 26 }) |step| for ([_]i32{ step, 3, 64, -3, 1 }) |value| try w.vi32(value);
    try testing.expect(std.mem.indexOf(u8, play.sink.bytes(0), w.written()) != null);
}

test "a swing at nothing is flagged in the next input" {
    var play: Play = try .init();
    defer play.sink.deinit();
    var w = try play.start(123);
    try w.vu32(42);
    try w.raw(&@as([12]u8, @splat(0)));
    try w.vi32(-1);
    try w.str("minecraft:player");
    try w.raw(&.{ 0, 0 });
    try testing.expect((try play.client(&w)).len != 0);
    try testing.expectEqual(@as(u64, 1 << 39), try play.input(0));
    try testing.expectEqual(@as(u64, 0), try play.input(0));
}

test "a tick full of broken blocks far away still fits" {
    var play: Play = try .init();
    defer play.sink.deinit();
    play.session.input_carries_breaking = true;
    for (0..v419.Pending.max_breaking) |_| {
        var w = try play.start(36);
        try w.vu64(5);
        try w.vi32(0);
        try w.vi32(29_999_999);
        try w.vu32(255);
        try w.vi32(-29_999_999);
        try w.vi32(5);
        _ = try play.client(&w);
    }
    try testing.expectEqual(@as(u64, 1 << 35), try play.input(0));
}

test "a stack split over every slot is one request that fits" {
    var play: Play = try .init();
    defer play.sink.deinit();
    var w = try play.start(147);
    try w.vu32(1);
    try w.vi32(-1);
    try w.vu32(36);
    for (0..36) |slot| {
        // Place one, from the cursor, into an empty slot
        try w.raw(&.{ 1, 1, 58, 0, 2, 12, @intCast(slot), 0 });
    }
    // One action here is eight bytes, and seventeen natively
    try testing.expectEqual(@as(usize, 2 + 1 + 1 + 1 + 36 * 17 + 5), (try play.client(&w)).len);
}

test "a skin list near the largest packet is not refused for its size" {
    const gpa = testing.allocator;
    const pixels = 1_900_000;
    var packet: support.ChunkBuilder = .{ .gpa = gpa };
    defer packet.deinit();
    try packet.byte(63);
    try packet.vu32(1);
    try packet.bytes(&.{ 1, 0 });
    try packet.bytes(&@as([16]u8, @splat(7)));
    try packet.bytes(&.{ 2, 1, 'A', 0, 0, 0, 0, 0, 0, 0 });
    // The skin: its ID, PlayFab ID and patch left empty
    try packet.bytes(&.{ 1, 's', 0 });
    try packet.bytes(&@as([8]u8, @splat(1)));
    try packet.vu32(pixels);
    const image = try gpa.alloc(u8, pixels);
    defer gpa.free(image);
    @memset(image, 0x55);
    try packet.bytes(image);
    try packet.byte(0);
    try packet.bytes(&@as([8]u8, @splat(0)));
    try packet.bytes(&.{ 0, 0, 0, 0, 0, 0, 1 });
    try packet.bytes(&.{ 1, 2, 3, 4 });
    try packet.bytes(&.{ 0, 0 });
    try packet.bytes(&.{ 0, 0, 0, 0, 0, 0, 0 });
    // Teacher, host, and the colour 1.16.100 lacks
    try packet.bytes(&.{ 0, 0, 0, 0, 0, 0, 0 });

    // As much as Bifrost gives for one packet
    var sink: support.Sink = try .init(gpa, 2 << 20);
    defer sink.deinit();
    const abi_sink = sink.abiSink();
    var session: v419.Session = .init(&Play.shared);
    var stats: mv.translate.Stats = .{};
    try testing.expectEqual(mv.translate.Result.handled, v419.fromBackend(&session, &stats, packet.list.items, &abi_sink));
    try testing.expectEqual(@as(u64, 0), stats.untranslatable);
    try testing.expectEqual(@as(usize, 1), sink.packets.items.len);
}
