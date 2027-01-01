//! How a backend's block runtime IDs relate to the stock ones the tables are
//! made of. A server that numbers blocks in order sorts its own blocks in
//! among the stock ones by the hash of their names, which moves every stock
//! block after them; one that sends hashes moves nothing.
const std = @import("std");
const wire = @import("../wire.zig");
const tables = @import("tables.zig");
const Reader = wire.Reader;
const Error = wire.Error;
const blocks = tables.blocks;

pub const Palette = struct {
    hashed: bool = false,
    /// Places in the stock order where the backend has blocks of its own,
    /// with how many such states there are up to and including that place
    gaps: [max_gaps]Gap = undefined,
    gap_count: u32 = 0,

    /// Blocks between the same two stock ones share a gap
    const max_gaps = blocks.name_count + 1;
    const Gap = struct { stock: u32, added: u32 };

    pub fn toStock(self: *const Palette, id: u32) ?u32 {
        if (self.hashed) return blocks.byHash(id);
        // The last gap that begins at or before this ID
        var lo: u32 = 0;
        var hi: u32 = self.gap_count;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (self.gaps[mid].stock + self.addedBefore(mid) <= id) lo = mid + 1 else hi = mid;
        }
        const stock = if (lo == 0) id else blk: {
            const gap = self.gaps[lo - 1];
            // Inside the gap is one of the backend's own blocks
            if (id < gap.stock + gap.added) return null;
            break :blk id - gap.added;
        };
        return if (stock < blocks.native_count) stock else null;
    }

    pub fn fromStock(self: *const Palette, stock: u32) u32 {
        if (self.hashed) return blocks.hash(stock);
        var lo: u32 = 0;
        var hi: u32 = self.gap_count;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (self.gaps[mid].stock <= stock) lo = mid + 1 else hi = mid;
        }
        return stock + self.addedBefore(lo);
    }

    fn addedBefore(self: *const Palette, index: u32) u32 {
        return if (index == 0) 0 else self.gaps[index - 1].added;
    }

    /// Makes room for one of the backend's own blocks.
    pub fn add(self: *Palette, name: []const u8, states: u32) Error!void {
        const at = place(name) orelse return;
        // No server has room for more, and sums must not overflow
        if (states > max_states or self.addedBefore(self.gap_count) + states > max_states) return error.Malformed;
        var index = self.gap_count;
        while (index > 0 and self.gaps[index - 1].stock >= at) index -= 1;
        if (index == self.gap_count or self.gaps[index].stock != at) {
            std.mem.copyBackwards(Gap, self.gaps[index + 1 .. self.gap_count + 1], self.gaps[index..self.gap_count]);
            self.gap_count += 1;
            self.gaps[index] = .{ .stock = at, .added = self.addedBefore(index) };
        }
        for (self.gaps[index..self.gap_count]) |*gap| gap.added += states;
    }

    const max_states = 1 << 24;

    /// The stock state that follows a block of this name, or null for a
    /// stock name, which takes the place it already has.
    fn place(name: []const u8) ?u32 {
        const wanted = fnv1(name);
        var lo: u32 = 0;
        var hi: u32 = blocks.name_count;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const have = blocks.name(mid).hash;
            if (have == wanted) return null;
            if (have < wanted) lo = mid + 1 else hi = mid;
        }
        return if (lo == blocks.name_count) blocks.native_count else blocks.name(lo).first;
    }
};

/// The first state of a stock block, as 1.16.100 shows it.
pub fn standIn(name: []const u8) ?u16 {
    const wanted = fnv1(name);
    for (0..blocks.name_count) |index| {
        const entry = blocks.name(@intCast(index));
        if (entry.hash == wanted) return blocks.toOld(entry.first);
    }
    return null;
}

/// FNV-1, which multiplies before it mixes, unlike the FNV-1a in std.
fn fnv1(name: []const u8) u64 {
    var hash: u64 = 0xcbf29ce484222325;
    for (name) |byte| hash = (hash *% 0x100000001b3) ^ byte;
    return hash;
}

/// How many states a block definition from StartGame describes: one for each
/// way to combine its properties and the states its traits add. Null when it
/// has a trait this does not know, which makes every ID after it a guess.
pub fn stateCount(r: *Reader) Error!?u32 {
    var states: u64 = 1;
    var known = true;
    const tag = try r.byte();
    if (tag == 0) return 1;
    if (tag != 10) return error.Malformed;
    _ = try r.str();
    while (true) {
        const kind = try r.byte();
        if (kind == 0) break;
        const key = try r.str();
        if (kind == 9 and std.mem.eql(u8, key, "properties")) {
            try eachCompound(r, &states, &known, property);
        } else if (kind == 9 and std.mem.eql(u8, key, "traits")) {
            try eachCompound(r, &states, &known, trait);
        } else try r.skipNbtPayload(kind, 1);
        if (states > Palette.max_states) return error.Malformed;
    }
    return if (known) @intCast(states) else null;
}

fn eachCompound(r: *Reader, states: *u64, known: *bool, comptime read: fn (*Reader, *u64, *bool) Error!void) Error!void {
    const kind = try r.byte();
    const count = try r.vi32();
    if (count < 0 or count > r.remaining()) return error.Malformed;
    if (count == 0) return;
    if (kind != 10) return error.Malformed;
    for (0..@intCast(count)) |_| {
        try read(r, states, known);
        if (states.* > Palette.max_states) return error.Malformed;
    }
}

/// { name, enum: [values] }
fn property(r: *Reader, states: *u64, _: *bool) Error!void {
    while (true) {
        const kind = try r.byte();
        if (kind == 0) return;
        const key = try r.str();
        if (kind == 9 and std.mem.eql(u8, key, "enum")) {
            const of = try r.byte();
            const count = try r.vi32();
            if (count < 0 or count > r.remaining()) return error.Malformed;
            for (0..@intCast(count)) |_| try r.skipNbtPayload(of, 3);
            states.* *|= @max(@as(u64, @intCast(count)), 1);
        } else try r.skipNbtPayload(kind, 3);
    }
}

const trait_states = [_]struct { []const u8, u8 }{
    .{ "cardinal_direction", 4 },
    .{ "facing_direction", 6 },
    .{ "block_face", 6 },
    .{ "vertical_half", 2 },
};

/// { name, enabled_states: { state: on } }
fn trait(r: *Reader, states: *u64, known: *bool) Error!void {
    while (true) {
        const kind = try r.byte();
        if (kind == 0) return;
        const key = try r.str();
        if (kind != 10 or !std.mem.eql(u8, key, "enabled_states")) {
            try r.skipNbtPayload(kind, 3);
            continue;
        }
        while (true) {
            const of = try r.byte();
            if (of == 0) break;
            const full = try r.str();
            const prefix = "minecraft:";
            const state = if (std.mem.startsWith(u8, full, prefix)) full[prefix.len..] else full;
            if (of != 1) return error.Malformed;
            if (!try r.boolean()) continue;
            for (trait_states) |entry| {
                if (!std.mem.eql(u8, state, entry[0])) continue;
                states.* *|= entry[1];
                break;
            } else known.* = false;
        }
    }
}

const testing = std.testing;

test "a backend's own blocks move the stock ones after them" {
    var palette: Palette = .{};
    try testing.expectEqual(@as(?u32, 5), palette.toStock(5));
    // A model built the slow way: every state in hash order, own ones marked
    const own = [_]struct { []const u8, u32 }{ .{ "zan:lamp", 1 }, .{ "zan:slab", 12 }, .{ "axolotl:concrete", 3 }, .{ "a:b", 1 }, .{ "minecraft:stone", 9 } };
    for (own) |block| try palette.add(block[0], block[1]);
    var id: u32 = 0;
    var own_states: u32 = 0;
    for (0..blocks.name_count + 1) |index| {
        const end = index == blocks.name_count;
        const first = if (end) blocks.native_count else blocks.name(@intCast(index)).first;
        for (own[0..4]) |block| {
            const at = Palette.place(block[0]).?;
            if (at != first) continue;
            for (0..block[1]) |_| {
                try testing.expectEqual(@as(?u32, null), palette.toStock(id));
                id += 1;
                own_states += 1;
            }
        }
        if (end) break;
        const next = if (index + 1 == blocks.name_count) blocks.native_count else blocks.name(@intCast(index + 1)).first;
        for (first..next) |stock| {
            try testing.expectEqual(@as(?u32, @intCast(stock)), palette.toStock(id));
            try testing.expectEqual(id, palette.fromStock(@intCast(stock)));
            id += 1;
        }
    }
    try testing.expectEqual(@as(u32, 17), own_states);
    try testing.expectEqual(@as(?u32, null), palette.toStock(id));
    try testing.expectEqual(@as(?u32, null), palette.toStock(std.math.maxInt(u32)));
}

test "stock names are found where the tables have them" {
    try testing.expectEqual(@as(?u32, null), Palette.place("minecraft:stone"));
    try testing.expectEqual(@as(?u32, null), Palette.place("minecraft:air"));
    try testing.expect(Palette.place("minecraft:not_a_block") != null);
}

test "every possible gap fits" {
    var palette: Palette = .{};
    var buf: [16]u8 = undefined;
    for (0..20_000) |n| try palette.add(std.fmt.bufPrint(&buf, "own:{d}", .{n}) catch unreachable, 1);
    try testing.expectEqual(@as(u32, 20_000), palette.addedBefore(palette.gap_count));
    for (0..blocks.native_count) |stock| try testing.expectEqual(@as(?u32, @intCast(stock)), palette.toStock(palette.fromStock(@intCast(stock))));
    try testing.expectError(error.Malformed, palette.add("own:huge", 1 << 25));
}

test "states are counted from properties and traits" {
    var buf: [512]u8 = undefined;
    const build = struct {
        fn key(w: *wire.Writer, tag: u8, name: []const u8) !void {
            try w.byte(tag);
            try w.str(name);
        }
        fn definition(out: []u8, state: []const u8) ![]const u8 {
            var w: wire.Writer = .init(out);
            try key(&w, 10, "");
            try key(&w, 3, "molangVersion");
            try w.vi32(12);
            try key(&w, 9, "properties");
            try w.byte(10);
            try w.vi32(2);
            for ([_]i32{ 2, 3 }) |values| {
                try key(&w, 8, "name");
                try w.str("zan:half");
                try key(&w, 9, "enum");
                try w.byte(3);
                try w.vi32(values);
                for (0..@intCast(values)) |v| try w.vi32(@intCast(v));
                try w.byte(0);
            }
            try key(&w, 9, "traits");
            try w.byte(10);
            try w.vi32(1);
            try key(&w, 8, "name");
            try w.str("minecraft:placement_direction");
            try key(&w, 10, "enabled_states");
            try key(&w, 1, "minecraft:facing_direction");
            try w.byte(0);
            try key(&w, 1, state);
            try w.byte(1);
            try w.byte(0);
            try w.byte(0);
            try w.byte(0);
            return w.written();
        }
    };
    var r: Reader = .init(try build.definition(&buf, "minecraft:cardinal_direction"));
    try testing.expectEqual(@as(?u32, 2 * 3 * 4), try stateCount(&r));
    try testing.expect(r.done());
    r = .init(try build.definition(&buf, "minecraft:something_new"));
    try testing.expectEqual(@as(?u32, null), try stateCount(&r));
    r = .init(&.{ 10, 0, 0 });
    try testing.expectEqual(@as(?u32, 1), try stateCount(&r));
}
