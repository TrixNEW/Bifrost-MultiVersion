//! Chunks. The native protocol stacks 24 sections from 64 below zero, each
//! knowing its own height, with biomes stored per section; 1.16.100 stacks 16
//! from zero with one biome per column. Block storage itself is laid out the
//! same on both sides, so only the palettes are rewritten.
const std = @import("std");
const wire = @import("../wire.zig");
const nbt = @import("../nbt.zig");
const root = @import("root.zig");
const tables = @import("tables.zig");
const item = @import("item.zig");
const Ctx = root.R.Ctx;
const Reader = wire.Reader;
const Writer = wire.Writer;
const Error = wire.Error;

/// Sections a 1.16.100 world has, from height zero up.
const old_sections = 16;
const cells = 4096;

/// Bytes of packed indices for a palette of this width.
fn wordBytes(bits: u8) Error!usize {
    return switch (bits) {
        1, 2, 3, 4, 5, 6, 8, 16 => (cells + 32 / @as(usize, bits) - 1) / (32 / @as(usize, bits)) * 4,
        else => error.Malformed,
    };
}

/// Whether every packed index is below `limit`. A client indexes its palette
/// with these without looking.
noinline fn indicesBelow(words: []const u8, bits: u8, limit: u32) bool {
    if (limit >= @as(u32, 1) << @intCast(bits)) return true;
    switch (bits) {
        inline 1, 2, 3, 4, 5, 6, 8, 16 => |width| {
            const per_word = 32 / width;
            const mask = (@as(u32, 1) << @intCast(width)) - 1;
            var left: u32 = cells;
            var at: usize = 0;
            while (at < words.len) : (at += 4) {
                var word = std.mem.readInt(u32, words[at..][0..4], .little);
                const here = @min(per_word, left);
                for (0..here) |_| {
                    if (word & mask >= limit) return false;
                    word >>= @intCast(width);
                }
                left -= here;
            }
        },
        else => unreachable, // Storage.read already checked the width.
    }
    return true;
}

const Storage = struct {
    bits: u8,
    words: []const u8,
    /// The palette's entries, still encoded
    palette: Reader,
    len: u32,

    fn read(r: *Reader) Error!Storage {
        const header = try r.byte();
        // Only palettes of runtime IDs travel; the other kind is for disk
        if (header & 1 == 0) return error.Malformed;
        const bits = header >> 1;
        if (bits == 0) {
            const start = r.pos;
            _ = try r.vi32();
            return .{ .bits = 0, .words = &.{}, .palette = .init(r.since(start)), .len = 1 };
        }
        const words = try r.take(try wordBytes(bits));
        const len = try r.vi32();
        if (len < 1 or len > cells) return error.Malformed;
        const start = r.pos;
        for (0..@intCast(len)) |_| _ = try r.vi32();
        return .{ .bits = bits, .words = words, .palette = .init(r.since(start)), .len = @intCast(len) };
    }

    fn indexAt(self: *const Storage, cell: u32) u32 {
        if (self.bits == 0) return 0;
        const per_word = 32 / @as(u32, self.bits);
        const word = std.mem.readInt(u32, self.words[cell / per_word * 4 ..][0..4], .little);
        return word >> @intCast(cell % per_word * self.bits) & ((@as(u32, 1) << @intCast(self.bits)) - 1);
    }
};

/// Blocks, and the water some of them stand in.
const shown_layers = 2;
/// At most what `writeUniform` writes: a header, the indices and a palette of one.
const uniform_bytes = 1 + cells / 8 + 1 + 5;

/// A layer of one block, in the narrowest form 1.16.100 reads.
fn writeUniform(w: *Writer, block: u32) Error!void {
    try w.byte(1 << 1 | 1);
    @memset(try w.room(cells / 32 * 4), 0);
    try w.vi32(1);
    try w.vi32(@bitCast(block));
}

fn writeEmptySection(w: *Writer) Error!void {
    try w.byte(8);
    try w.byte(1);
    try writeUniform(w, tables.blocks.old_air);
}

/// Where the first section of a dimension sits, in sections from zero.
fn lowestSection(dimension: i32) i32 {
    return if (dimension == 0) -4 else 0;
}

fn biomeSections(dimension: i32) Error!u32 {
    return switch (dimension) {
        0 => 24,
        1 => 8,
        2 => 16,
        else => error.Unsupported,
    };
}

/// A biome 1.16.100 has for one it may not.
fn oldBiome(id: i32) u8 {
    return switch (id) {
        0...181 => @intCast(id),
        // The mountain and snow biomes of later versions
        182, 183, 184, 189 => 3,
        185 => 30,
        186 => 1,
        191 => 6,
        192 => 132,
        193 => 29,
        else => 1,
    };
}

pub fn levelChunk(c: *Ctx, r: *Reader) Error!void {
    const x = try r.vi32();
    const z = try r.vi32();
    const dimension = try r.vi32();
    const sections = try r.vu32();
    if (sections > 64) return error.Malformed;
    // A limit means the client is to ask for sections one by one, which
    // 1.16.100 cannot
    if (try r.boolean()) return error.Unsupported;
    const cached = try r.boolean();
    const hashes = try r.count(8);
    try r.skip(@as(usize, hashes) * 8);
    // The client was told not to use its cache; its blobs are in the native form
    if (cached or hashes != 0) return error.Unsupported;
    var in: Reader = .init(try r.str());

    var w = try c.begin(58, in.data.len + old_sections * shown_layers * uniform_bytes + 1024);
    try w.vi32(x);
    try w.vi32(z);
    const count_at = w.pos;
    try w.byte(0);
    try w.boolean(false);
    const prefix = try w.room(5);
    const start = w.pos;

    var next: i32 = 0;
    for (0..sections) |index| {
        const version = try in.byte();
        const layers = try in.byte();
        const height: i32 = switch (version) {
            8 => lowestSection(dimension) + @as(i32, @intCast(index)),
            9 => @as(i8, @bitCast(try in.byte())),
            else => return error.Unsupported,
        };
        const shown = height >= 0 and height < old_sections;
        if (shown) {
            if (height < next) return error.Malformed;
            while (next < height) : (next += 1) try writeEmptySection(&w);
            next = height + 1;
            try w.byte(8);
            try w.byte(@min(layers, shown_layers));
        }
        for (0..layers) |layer| {
            const header = in.pos;
            var storage: Storage = try .read(&in);
            if (!shown or layer >= shown_layers) continue;
            if (storage.bits == 0) {
                try writeUniform(&w, c.session.blockToOld(@bitCast(try storage.palette.vi32())));
                continue;
            }
            if (!indicesBelow(storage.words, storage.bits, storage.len)) return error.Malformed;
            try w.byte(in.data[header]);
            try w.raw(storage.words);
            try w.vi32(@intCast(storage.len));
            for (0..storage.len) |_| try w.vi32(c.session.blockToOld(@bitCast(try storage.palette.vi32())));
        }
    }
    w.buf[count_at] = @intCast(next);

    // One biome per column, taken at the height most of the world is built at
    const biome_sections = try biomeSections(dimension);
    const sampled = @min(biome_sections - 1, @as(u32, @intCast(4 - lowestSection(dimension))));
    var storage: ?Storage = null;
    for (0..biome_sections) |index| {
        // A section can say it has the biomes of the one below
        if (index != 0 and in.remaining() != 0 and in.data[in.pos] == 0xff) {
            in.pos += 1;
        } else if (index <= sampled) {
            storage = try .read(&in);
        } else _ = try Storage.read(&in);
    }
    const biomes = try w.room(256);
    var source = storage orelse return error.Malformed;
    if (source.bits == 0) {
        @memset(biomes, oldBiome(try source.palette.vi32()));
    } else try writePalettedBiomes(&source, biomes);

    // Border blocks, which only an education world has
    try in.skip(try in.byte());
    try w.byte(0);
    while (!in.done()) {
        if (c.session.shared.raw_block_entities) try w.raw(try in.nbt()) else try nbt.blockEntity(&in, &w);
    }
    item.closePrefix(&w, prefix, start, @intCast(w.pos - start));
    try c.send(&w);
}

noinline fn writePalettedBiomes(source: *Storage, biomes: []u8) Error!void {
    var mapped: [cells]u8 = undefined;
    for (mapped[0..source.len]) |*biome| biome.* = oldBiome(try source.palette.vi32());
    for (0..16) |bx| {
        for (0..16) |bz| {
            const index = source.indexAt(@intCast(bx << 8 | bz << 4));
            if (index >= source.len) return error.Malformed;
            biomes[bz << 4 | bx] = mapped[index];
        }
    }
}

pub fn blockActorData(c: *Ctx, p: wire.Pipe) Error!void {
    const cb = @import("clientbound.zig");
    try cb.blockPos(p);
    if (c.session.shared.raw_block_entities) try p.nbt() else try nbt.blockEntity(p.r, p.w);
}

/// 1.16.100 keeps chunks it has seen and would take hashes in place of them.
/// The hashes would be of the native form, so it is told the server has no
/// such cache.
pub fn clientCacheStatus(_: *Ctx, p: wire.Pipe) Error!void {
    _ = try p.r.boolean();
    try p.w.boolean(false);
}
