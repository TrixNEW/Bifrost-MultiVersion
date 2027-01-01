//! Entity metadata and the packets that carry it. The native protocol gained a
//! metadata key and an entity flag in the middle of the numbering 1.16.100
//! uses, and frames each value with its type twice.
const std = @import("std");
const wire = @import("../wire.zig");
const root = @import("root.zig");
const item = @import("item.zig");
const cb = @import("clientbound.zig");
const Ctx = root.R.Ctx;
const Pipe = wire.Pipe;
const Reader = wire.Reader;
const Writer = wire.Writer;
const Error = wire.Error;

/// The native key 1.16.100 lacks; the keys after it sit one lower there.
const added_key = 60;
/// The last native key 1.16.100 has a counterpart for.
const last_key = 110;
const flags_key = 0;
const more_flags_key = 92;
const variant_key = 2;
/// The native flag 1.16.100 lacks; the flags after it sit one lower there.
const added_flag = 46;
/// The last native flag 1.16.100 has a counterpart for.
const last_flag = 95;

const Kind = enum(u8) { byte, short, int, float, string, compound, block_pos, long, vec3 };

fn skipValue(r: *Reader, kind: Kind) Error!void {
    switch (kind) {
        .byte => try r.skip(1),
        .short => try r.skip(2),
        .int => _ = try r.vi32(),
        .float => try r.skip(4),
        .string => _ = try r.str(),
        .compound => try r.skipNbt(),
        .block_pos => inline for (0..3) |_| {
            _ = try r.vi32();
        },
        .long => _ = try r.vi64(),
        .vec3 => try r.skip(12),
    }
}

/// Native flags without the one 1.16.100 lacks, as its two words.
fn oldFlags(first: u64, second: u64) [2]u64 {
    const all = @as(u128, second) << 64 | first;
    const kept = all & ((@as(u128, 1) << (last_flag + 1)) - 1);
    const below = kept & ((@as(u128, 1) << added_flag) - 1);
    const above = kept >> (added_flag + 1) << added_flag;
    const old = below | above;
    return .{ @truncate(old), @truncate(old >> 64) };
}

/// 1.16.100 flags with room made for the one it lacks.
fn nativeFlags(first: u64, second: u64) [2]u64 {
    const all = (@as(u128, second) << 64 | first) & ((@as(u128, 1) << last_flag) - 1);
    const below = all & ((@as(u128, 1) << added_flag) - 1);
    const above = all >> added_flag << (added_flag + 1);
    const native = below | above;
    return .{ @truncate(native), @truncate(native >> 64) };
}

/// What a hook may change about one value on its way to the client.
pub const Variant = enum { keep, falling_block };

/// Reads native metadata and writes what 1.16.100 has of it, in key order.
pub fn down(s: *const root.Session, r: *Reader, w: *Writer, variant: Variant) Error!void {
    // Each 1.16.100 key's value in the input, the last one if a key repeats
    var values: [last_key][]const u8 = @splat(&.{});
    var kinds: [last_key]Kind = undefined;
    var first: ?u64 = null;
    var second: ?u64 = null;
    for (0..try r.count(4)) |_| {
        const key = try r.vu32();
        const selector = try r.vu32();
        if (selector > @backingInt(Kind.vec3) or try r.byte() != selector) return error.Malformed;
        const kind: Kind = @fromBackingInt(@intCast(selector));
        const start = r.pos;
        if ((key == flags_key or key == more_flags_key) and kind == .long) {
            const word: u64 = @bitCast(try r.vi64());
            if (key == flags_key) first = word else second = word;
            continue;
        }
        try skipValue(r, kind);
        if (key == flags_key) first = 0;
        if (key == more_flags_key) second = 0;
        if (key == flags_key or key == more_flags_key or key == added_key or key > last_key) continue;
        const old = if (key > added_key) key - 1 else key;
        values[old] = r.since(start);
        kinds[old] = kind;
    }
    var flags: [2]u64 = .{ 0, 0 };
    const any_flags = first != null or second != null;
    if (any_flags) flags = oldFlags(first orelse 0, second orelse 0);
    const second_sent = any_flags and (flags[1] != 0 or second != null);

    var count: u32 = @intFromBool(any_flags) + @as(u32, @intFromBool(second_sent));
    for (values) |value| count += @intFromBool(value.len != 0);
    try w.vu32(count);
    for (values, 0..) |value, key| {
        if (key == flags_key and any_flags) {
            try w.vu32(flags_key);
            try w.vu32(@backingInt(Kind.long));
            try w.vi64(@bitCast(flags[0]));
        } else if (key == more_flags_key - 1 and second_sent) {
            try w.vu32(more_flags_key - 1);
            try w.vu32(@backingInt(Kind.long));
            try w.vi64(@bitCast(flags[1]));
        }
        if (value.len == 0) continue;
        try w.vu32(@intCast(key));
        try w.vu32(@backingInt(kinds[key]));
        if (key == variant_key and variant == .falling_block and kinds[key] == .int) {
            // A falling block's variant is the block that falls
            var at: Reader = .init(value);
            try w.vi32(s.blockToOld(@bitCast(try at.vi32())));
        } else try w.raw(value);
    }
}

/// Skips the properties the native protocol sends after metadata.
fn skipProperties(r: *Reader) Error!void {
    for (0..try r.count(2)) |_| {
        _ = try r.vu32();
        _ = try r.vi32();
    }
    for (0..try r.count(5)) |_| {
        _ = try r.vu32();
        try r.skip(4);
    }
}

/// Entity links, which lost a trailing speed on the way back to 1.16.100.
fn links(r: *Reader, w: *Writer) Error!void {
    const count = try r.count(8);
    try w.vu32(count);
    for (0..count) |_| {
        try w.vi64(try r.vi64());
        try w.vi64(try r.vi64());
        try w.raw(try r.take(3));
        try r.skip(4);
    }
}

/// What rides a block rather than an entity, which 1.16.100 cannot show.
fn skipBlockPassenger(r: *Reader) Error!void {
    if (!try r.boolean()) return;
    inline for (0..3) |_| _ = try r.vi32();
    try r.skip(45);
}

fn skipMetadata(r: *Reader) Error!void {
    for (0..try r.count(4)) |_| {
        _ = try r.vu32();
        const selector = try r.vu32();
        if (selector > @backingInt(Kind.vec3) or try r.byte() != selector) return error.Malformed;
        try skipValue(r, @fromBackingInt(@intCast(selector)));
    }
}

pub fn setActorData(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    try down(c.session, p.r, p.w, .keep);
    try skipProperties(p.r);
    _ = try p.vu64();
}

pub fn addItemActor(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vi64();
    _ = try p.vu64();
    if (!try item.convertDown(c.session, p.r, p.w, .instance, .stack)) {
        c.skip = true;
        return;
    }
    _ = try p.bytes(24);
    try down(c.session, p.r, p.w, .keep);
    _ = try p.byte();
}

pub fn addActor(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vi64();
    _ = try p.vu64();
    const kind = try p.str();
    _ = try p.bytes(36);
    try p.r.skip(4);
    const attributes = try p.vu32();
    for (0..attributes) |_| {
        _ = try p.str();
        _ = try p.bytes(12);
    }
    try down(c.session, p.r, p.w, if (std.mem.eql(u8, kind, "minecraft:falling_block")) .falling_block else .keep);
    try skipProperties(p.r);
    try links(p.r, p.w);
    try skipBlockPassenger(p.r);
}

pub fn addPlayer(c: *Ctx, r: *Reader) Error!void {
    var w = try c.begin(12, r.remaining() + r.remaining() / 2 + 64);
    try w.raw(try r.take(16));
    try w.str(try r.str());
    const runtime = try r.vu64();
    const chat = try r.str();
    const placed = try r.take(36);
    const held = try item.Stack.read(r, .instance);
    _ = try r.vi32();
    // The unique ID leads in 1.16.100 and trails the metadata natively
    var metadata = r.*;
    try skipMetadata(r);
    try skipProperties(r);
    const abilities = try cb.Abilities.read(r);
    try w.vi64(@bitCast(std.mem.readInt(u64, abilities.player[0..8], .little)));
    try w.vu64(runtime);
    try w.str(chat);
    try w.raw(placed);
    if (!try item.down(c.session, &held, &w, .stack)) c.stats.bump(.fallbacks);
    try down(c.session, &metadata, &w, .keep);
    try abilities.write(&w, 0);
    try links(r, &w);
    try skipBlockPassenger(r);
    try w.str(try r.str());
    try w.raw(try r.take(4));
    try c.send(&w);
}
