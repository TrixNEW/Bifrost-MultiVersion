//! The packets that set a world up for a client: the game start with its
//! registries, and the biome list.
const std = @import("std");
const wire = @import("../wire.zig");
const root = @import("root.zig");
const tables = @import("tables.zig");
const palette = @import("palette.zig");
const cb = @import("clientbound.zig");
const Ctx = root.R.Ctx;
const Pipe = wire.Pipe;
const Reader = wire.Reader;
const Error = wire.Error;

/// 1.16.100's own biome definitions. The native list is in a later format
/// and names biomes this client does not have.
const biomes = @embedFile("data/biomes.nbt");

pub fn biomeDefinitionList(c: *Ctx, _: *Reader) Error!void {
    var w = try c.begin(122, biomes.len);
    try w.raw(biomes);
    try c.send(&w);
}

/// 1.16.100's movement modes: the server decides, and the server decides and
/// can rewind the client to correct it.
const movement_server = 1;
const movement_server_with_rewind = 2;

pub fn startGame(c: *Ctx, r: *Reader) Error!void {
    var w = try c.begin(11, r.remaining() + tables.items.start_game_table.len + 64);
    const p: Pipe = .{ .r = r, .w = &w };
    const own_id = try p.vi64();
    _ = try p.vu64();
    _ = try p.vi32();
    _ = try p.bytes(20);
    // The seed grew to 64 bits; the client only uses it for what it draws itself
    try w.vi32(@truncate(try r.int(i64)));
    _ = try p.bytes(2);
    _ = try p.str();
    _ = try p.vi32();
    _ = try p.vi32();
    _ = try p.vi32();
    try r.skip(1);
    _ = try p.vi32();
    try cb.blockPos(p);
    _ = try p.byte();
    _ = try r.vi32();
    try r.skip(3);
    _ = try p.vi32();
    try w.vi32(@bitCast(try r.vu32()));
    _ = try p.byte();
    _ = try p.str();
    _ = try p.bytes(11);
    _ = try p.vi32();
    _ = try p.vi32();
    _ = try p.bytes(2);
    try cb.gameRules(p);
    const experiments = try p.int(u32);
    if (experiments > r.remaining() / 2) return error.Malformed;
    for (0..experiments) |_| {
        _ = try p.str();
        _ = try p.byte();
    }
    _ = try p.bytes(3);
    try w.vi32(try r.byte());
    _ = try p.bytes(11);
    try r.skip(3);
    // The client is told its own version, whatever the backend runs
    _ = try r.str();
    try w.str(root.minecraft_version);
    _ = try p.bytes(9);
    _ = try r.str();
    _ = try r.str();
    const forced = try r.boolean() and try r.boolean();
    try w.boolean(forced);
    if (forced) try w.boolean(true);
    try r.skip(2);
    _ = try r.vi32();
    try r.skip(1);
    _ = try p.str();
    _ = try p.str();
    _ = try p.str();
    _ = try p.byte();
    const rewind = try r.vi32();
    const input_carries_breaking = try r.boolean();
    try w.vu32(if (rewind > 0) movement_server_with_rewind else movement_server);
    _ = try p.bytes(8);
    _ = try p.vi32();
    // The client has its own block table, and would take entries here as
    // additions to it. The backend's additions are blocks it cannot show, but
    // they move the numbers of those it can.
    var blocks: root.Palette = .{};
    var certain = true;
    for (0..try r.count(2)) |_| {
        const name = try r.str();
        try blocks.add(name, try palette.stateCount(r) orelse blk: {
            certain = false;
            break :blk 1;
        });
    }
    try w.vu32(0);
    try w.raw(tables.items.start_game_table);
    _ = try p.str();
    _ = try p.byte();
    _ = try r.str();
    try r.skipNbt();
    try r.skip(8 + 16 + 1);
    blocks.hashed = try r.boolean();
    if (!certain and !blocks.hashed) {
        c.stats.bump(.registry_mismatches);
        return error.Unsupported;
    }
    try c.send(&w);
    c.session.own_id = own_id;
    c.session.input_carries_breaking = input_carries_breaking;
    c.session.blocks = blocks;
    c.session.pending = .{};
}

/// The backend's list of items. 1.16.100 has its own, fixed list, so this is
/// only checked against the one the tables were made from: an item of the
/// backend's own is fine as long as it does not take a stock item's number.
/// The client is told of no items with components, as it knows none of these.
pub fn itemRegistry(c: *Ctx, p: Pipe) Error!void {
    const r = p.r;
    var stock = true;
    for (0..try r.count(6)) |_| {
        const name = try r.str();
        const id = try r.int(i16);
        try r.skip(1);
        _ = try r.vi32();
        try r.skipNbt();
        if (tables.items.nativeId(name)) |expected| {
            if (expected != id) stock = false;
        } else if (tables.items.nativeUsed(id)) stock = false;
    }
    c.session.items_stock = stock;
    if (!stock) c.stats.bump(.registry_mismatches);
    try p.w.vu32(0);
}
