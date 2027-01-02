//! Native packets on their way to a 1.16.100 client.
const std = @import("std");
const wire = @import("../wire.zig");
const root = @import("root.zig");
const Ctx = root.R.Ctx;
const Pipe = wire.Pipe;
const Reader = wire.Reader;
const Error = wire.Error;

/// A block position with the unsigned height 1.16.100 used.
pub fn blockPos(p: Pipe) Error!void {
    _ = try p.vi32();
    try p.w.vu32(@bitCast(try p.r.vi32()));
    _ = try p.vi32();
}

pub fn disconnect(_: *Ctx, p: Pipe) Error!void {
    _ = try p.r.vi32();
    if (try p.boolean()) return;
    _ = try p.str();
}

pub fn actorEvent(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    const event = try p.byte();
    const data = try p.r.vi32();
    // Eating names the item eaten
    if (event == 57) {
        const bits: u32 = @bitCast(data);
        const id: i16 = @bitCast(@as(u16, @truncate(bits >> 16)));
        if (c.session.itemToOld(id, bits & 0xffff, 0)) |mapped| {
            try p.w.vi32(@bitCast(@as(u32, @as(u16, @bitCast(@as(i16, @truncate(mapped.id))))) << 16 | (bits & 0xffff)));
            return;
        }
    }
    try p.w.vi32(data);
}

/// The extra value of a level sound on the other side, or null when the sound
/// cannot be told there. Some sounds carry a block, and notes an instrument
/// whose numbers changed.
pub fn soundData(s: *const root.Session, name: []const u8, extra: i32, direction: root.Direction) ?i32 {
    const eql = std.mem.eql;
    if (eql(u8, name, "note")) return switch (extra >> 8) {
        5, 7 => extra + (1 << 8),
        6, 8 => extra - (1 << 8),
        else => extra,
    };
    const block_sounds = [_][]const u8{ "door.open", "door.close", "trapdoor.open", "trapdoor.close", "fence_gate.open", "fence_gate.close", "place", "hit", "item.use.on" };
    const carries_block = for (block_sounds) |sound| {
        if (eql(u8, name, sound)) break true;
    } else false;
    if (!carries_block or extra == -1) return extra;
    return switch (direction) {
        .clientbound => if (s.blocks.hashed or extra >= 0) s.blockToOld(@bitCast(extra)) else extra,
        .serverbound => if (extra >= 0) @bitCast(s.blockToNative(@intCast(extra)) orelse return null) else extra,
    };
}

pub fn mobEffect(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    _ = try p.byte();
    _ = try p.vi32();
    _ = try p.vi32();
    _ = try p.byte();
    _ = try p.vi32();
}

pub fn updateAttributes(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    const count = try p.r.count(25);
    try p.w.vu32(count);
    for (0..count) |_| {
        _ = try p.bytes(12);
        try p.r.skip(8);
        _ = try p.bytes(4);
        _ = try p.str();
        for (0..try p.r.count(15)) |_| {
            _ = try p.r.str();
            _ = try p.r.str();
            try p.r.skip(13);
        }
    }
    _ = try p.vu64();
}

pub fn hurtArmour(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vi32();
    _ = try p.vi32();
}

pub fn setActorMotion(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    _ = try p.bytes(12);
}

pub fn setActorLink(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vi64();
    _ = try p.vi64();
    _ = try p.bytes(3);
}

pub fn containerOpen(c: *Ctx, p: Pipe) Error!void {
    // A native client names the kind of container again when it closes one
    const window = try p.bytes(2);
    c.session.window = window[0];
    c.session.window_kind = window[1];
    try blockPos(p);
    _ = try p.vi64();
}

pub fn containerClose(_: *Ctx, p: Pipe) Error!void {
    _ = try p.byte();
    _ = try p.r.byte();
    _ = try p.byte();
}

pub fn changeDimension(c: *Ctx, r: *Reader) Error!void {
    var w = try c.begin(61, 18);
    try w.vi32(try r.vi32());
    try w.raw(try r.take(13));
    try c.send(&w);
    c.session.pending = .{};
    c.session.window_kind = 0;
}

pub fn transfer(_: *Ctx, p: Pipe) Error!void {
    _ = try p.str();
    _ = try p.bytes(2);
}

pub fn playSound(_: *Ctx, p: Pipe) Error!void {
    _ = try p.str();
    try blockPos(p);
    _ = try p.bytes(8);
}

pub fn stopSound(_: *Ctx, p: Pipe) Error!void {
    _ = try p.str();
    _ = try p.byte();
}

pub fn setTitle(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vi32();
    _ = try p.str();
    _ = try p.vi32();
    _ = try p.vi32();
    _ = try p.vi32();
}

pub fn spawnParticleEffect(_: *Ctx, p: Pipe) Error!void {
    _ = try p.byte();
    _ = try p.vi64();
    _ = try p.bytes(12);
    _ = try p.str();
}

pub fn networkChunkPublisherUpdate(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vi32();
    _ = try p.vi32();
    _ = try p.vi32();
    _ = try p.vu32();
}

pub fn networkSettings(_: *Ctx, p: Pipe) Error!void {
    _ = try p.bytes(2);
}

pub fn updatePlayerGameType(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vi32();
    _ = try p.vi64();
}

pub fn animateEntity(_: *Ctx, p: Pipe) Error!void {
    _ = try p.str();
    _ = try p.str();
    _ = try p.str();
    try p.r.skip(4);
    _ = try p.str();
    try p.rest();
}

pub fn cameraShake(_: *Ctx, p: Pipe) Error!void {
    _ = try p.bytes(9);
}

pub fn correctPlayerMovePrediction(_: *Ctx, p: Pipe) Error!void {
    try p.r.skip(1);
    _ = try p.bytes(24);
    try p.r.skip(8);
    if (try p.r.boolean()) try p.r.skip(4);
    _ = try p.byte();
    _ = try p.vu64();
}

pub fn playerArmourDamage(_: *Ctx, p: Pipe) Error!void {
    var flags: u8 = 0;
    var damage: [4]i32 = @splat(0);
    for (0..try p.r.count(3)) |_| {
        const slot = try p.r.vi32();
        const value = try p.r.int(i16);
        if (slot < 0 or slot >= 4) continue;
        flags |= @as(u8, 1) << @intCast(slot);
        damage[@intCast(slot)] = value;
    }
    try p.w.byte(flags);
    for (damage, 0..) |value, slot| {
        if (flags & (@as(u8, 1) << @intCast(slot)) != 0) try p.w.vi32(value);
    }
}

pub fn blockActorData(_: *Ctx, p: Pipe) Error!void {
    try blockPos(p);
    try p.rest();
}

pub fn passThrough(_: *Ctx, p: Pipe) Error!void {
    try p.rest();
}

const skins = @import("skin.zig");
const sounds = @import("sounds.zig");

pub fn movePlayer(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    _ = try p.bytes(24);
    const mode = try p.byte();
    _ = try p.byte();
    _ = try p.vu64();
    var teleport: [8]u8 = @splat(0);
    if (try p.r.boolean()) teleport = (try p.r.take(8))[0..8].*;
    if (mode == 2) try p.w.raw(&teleport);
    _ = try p.vu64();
}

pub fn resourcePacksInfo(_: *Ctx, p: Pipe) Error!void {
    _ = try p.byte();
    _ = try p.r.byte();
    _ = try p.byte();
    try p.r.skip(17);
    _ = try p.r.str();
    const count = try p.r.count(32);
    if (count > std.math.maxInt(u16)) return error.Malformed;
    try p.w.int(u16, 0);
    try p.w.int(u16, @intCast(count));
    for (0..count) |_| {
        try skins.uuidText(p.w, (try p.r.take(16))[0..16]);
        _ = try p.str();
        _ = try p.bytes(8);
        _ = try p.str();
        _ = try p.str();
        _ = try p.str();
        _ = try p.byte();
        try p.r.skip(2);
        _ = try p.r.str();
    }
}

/// Vanilla packs of later versions, which a 1.16.100 client cannot have.
const newer_vanilla_packs = [_][]const u8{
    "d34cfa4b-2ad1-453d-a0db-668b429a3ea0", "b41c2785-c512-4a49-af56-3a87afd47c57", "a4df0cb3-17be-4163-88d7-fcf7002b935d",
    "d19adffe-a2e1-4b02-8436-ca4583368c89", "85d5603d-2824-4b21-8044-34f441f4fce1", "e977cd13-0a11-4618-96fb-03dfe9c43608",
    "0674721c-a0aa-41a1-9ba8-1ed33ea3e7ed",
};

fn newerVanillaPack(uuid: []const u8) bool {
    for (newer_vanilla_packs) |pack| {
        if (std.mem.eql(u8, pack, uuid)) return true;
    }
    return false;
}

pub fn resourcePackStack(_: *Ctx, p: Pipe) Error!void {
    _ = try p.byte();
    try p.w.vu32(0);
    const count = try p.r.count(3);
    const packs = p.r.pos;
    var kept: u32 = 0;
    for (0..count) |_| {
        if (!newerVanillaPack(try p.r.str())) kept += 1;
        _ = try p.r.str();
        _ = try p.r.str();
    }
    try p.w.vu32(kept);
    var again: Reader = .init(p.r.since(packs));
    for (0..count) |_| {
        const start = again.pos;
        const keep = !newerVanillaPack(try again.str());
        _ = try again.str();
        _ = try again.str();
        if (keep) try p.w.raw(again.since(start));
    }
    // The base game version and the experiments are those of the client's own game
    try p.w.str(root.minecraft_version);
    try p.w.int(u32, 0);
    try p.w.boolean(false);
}

pub fn text(_: *Ctx, p: Pipe) Error!void {
    const translate = try p.r.byte();
    _ = try p.r.byte();
    const kind = try p.byte();
    try p.w.byte(translate);
    switch (kind) {
        1, 7, 8 => {
            _ = try p.str();
            _ = try p.str();
        },
        0, 5, 6, 9, 10, 11 => _ = try p.str(),
        2, 3, 4 => {
            _ = try p.str();
            for (0..try p.vu32()) |_| _ = try p.str();
            _ = try p.r.byte();
        },
        else => return error.Malformed,
    }
    _ = try p.str();
    _ = try p.str();
}

/// Game rules, without the ones 1.16.100 would not know.
pub fn gameRules(p: Pipe) Error!void {
    const count = try p.r.count(3);
    var scan = p.r.*;
    var kept: u32 = 0;
    for (0..count) |_| {
        if (!unknownRule(try scan.str())) kept += 1;
        try scan.skip(1);
        switch (try scan.vu32()) {
            1 => try scan.skip(1),
            2, 3 => try scan.skip(4),
            else => return error.Malformed,
        }
    }
    try p.w.vu32(kept);
    for (0..count) |_| {
        const name = try p.r.str();
        try p.r.skip(1);
        const kind = try p.r.vu32();
        const value = try p.r.take(if (kind == 1) 1 else 4);
        if (unknownRule(name)) continue;
        try p.w.str(name);
        try p.w.vu32(kind);
        if (kind == 2) try p.w.vu32(std.mem.readInt(u32, value[0..4], .little)) else try p.w.raw(value);
    }
}

fn unknownRule(name: []const u8) bool {
    return std.mem.eql(u8, name, "locatorBar");
}

pub fn gameRulesChanged(_: *Ctx, p: Pipe) Error!void {
    try gameRules(p);
}

pub fn setScoreboardIdentity(_: *Ctx, p: Pipe) Error!void {
    const action = try p.byte();
    for (0..try p.vu32()) |_| {
        _ = try p.vi64();
        const entity: i64 = if (try p.r.boolean()) try p.r.vi64() else 0;
        if (action == 0) try p.w.vi64(entity);
    }
}

pub fn bossEvent(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vi64();
    const kind = try p.r.byte();
    // Joining and leaving a bar name a player, which the native packet no
    // longer does, and only a client asks for a bar
    if (kind == 1 or kind == 3 or kind == 8) {
        c.skip = true;
        return;
    }
    try p.w.vu32(kind);
    const title = try p.r.str();
    _ = try p.r.str();
    const health = try p.r.take(4);
    const colour = try p.r.byte();
    const overlay = try p.r.byte();
    switch (kind) {
        0 => {
            try p.w.str(title);
            try p.w.raw(health);
            try p.w.int(u16, 0);
            try p.w.vu32(colour);
            try p.w.vu32(overlay);
        },
        2 => {},
        4 => try p.w.raw(health),
        5 => try p.w.str(title),
        6 => {
            try p.w.int(u16, 0);
            try p.w.vu32(colour);
            try p.w.vu32(overlay);
        },
        7 => {
            try p.w.vu32(colour);
            try p.w.vu32(overlay);
        },
        else => return error.Malformed,
    }
}

pub const command_origins = [_][]const u8{
    "player", "commandblock", "minecartcommandblock", "devconsole",   "test",        "automationplayer",         "clientautomation", "dedicatedserver",
    "entity", "virtual",      "gameargument",         "entityserver", "precompiled", "gamedirectorentityserver", "scripting",        "executecontext",
};
const command_output_types = [_][]const u8{ "none", "lastoutput", "silent", "alloutput", "dataset" };

fn enumIndex(comptime names: []const []const u8, name: []const u8) Error!u32 {
    for (names, 0..) |candidate, index| {
        if (std.mem.eql(u8, candidate, name)) return @intCast(index);
    }
    return error.Malformed;
}

/// A command origin, which the native protocol names and 1.16.100 numbers.
pub fn commandOrigin(p: Pipe) Error!void {
    const origin = try enumIndex(&command_origins, try p.r.str());
    try p.w.vu32(origin);
    _ = try p.bytes(16);
    _ = try p.str();
    const player = try p.r.int(i64);
    if (origin == 3 or origin == 4) try p.w.vi64(player);
}

pub fn commandOutput(_: *Ctx, p: Pipe) Error!void {
    try commandOrigin(p);
    const kind = try enumIndex(&command_output_types, try p.r.str());
    try p.w.byte(@intCast(kind));
    try p.w.vu32(try p.r.int(u32));
    for (0..try p.vu32()) |_| {
        const message = try p.r.str();
        _ = try p.byte();
        try p.w.str(message);
        for (0..try p.vu32()) |_| _ = try p.str();
        if (try p.r.boolean()) _ = try p.r.str();
    }
    const data: []const u8 = if (try p.r.boolean()) try p.r.str() else "";
    if (kind == 4) try p.w.str(data);
}

pub fn emote(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    _ = try p.str();
    _ = try p.r.vu32();
    _ = try p.r.str();
    _ = try p.r.str();
    _ = try p.byte();
}

pub fn educationSettings(_: *Ctx, p: Pipe) Error!void {
    _ = try p.str();
    _ = try p.str();
    _ = try p.byte();
    _ = try p.r.byte();
    _ = try p.r.str();
    _ = try p.r.str();
    if (try p.r.boolean()) {
        if (try p.r.boolean()) _ = try p.r.byte();
    }
    if (try p.boolean()) _ = try p.str();
    _ = try p.byte();
}

pub fn moveActorDelta(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    var flags: u16 = 0;
    var values: [15]u8 = undefined;
    var len: usize = 0;
    inline for (.{ 4, 4, 4, 1, 1, 1 }, 0..) |size, bit| {
        if (try p.r.boolean()) {
            flags |= 1 << bit;
            @memcpy(values[len..][0..size], try p.r.take(size));
            len += size;
        }
    }
    if (try p.r.boolean()) flags |= 0x40;
    if (try p.r.boolean()) flags |= 0x100;
    _ = try p.r.byte();
    if (try p.r.boolean()) flags |= 0x80;
    try p.w.int(u16, flags);
    try p.w.raw(values[0..len]);
}

pub fn playerSkin(_: *Ctx, p: Pipe) Error!void {
    _ = try p.bytes(16);
    const skin = try skins.Skin.read(p.r);
    try skin.write(p.w);
    _ = try p.str();
    _ = try p.str();
    try p.w.boolean(skin.trusted);
}

const ListEntry = struct {
    add: bool,
    uuid: *const [16]u8,
    /// Unique ID, name and XUID
    who: []const u8 = &.{},
    /// Platform chat ID and build platform, past the PlayFab ID 1.16.100 lacks
    platform: []const u8 = &.{},
    skin: skins.Skin = undefined,
    /// Teacher and host
    tail: *const [2]u8 = undefined,
};

fn listEntry(r: *Reader) Error!ListEntry {
    const add = try r.vu32() == 1;
    _ = try r.byte();
    var entry: ListEntry = .{ .add = add, .uuid = (try r.take(16))[0..16] };
    if (!add) return entry;
    const start = r.pos;
    _ = try r.vi64();
    _ = try r.str();
    _ = try r.str();
    entry.who = r.since(start);
    _ = try r.str();
    const platform = r.pos;
    _ = try r.str();
    try r.skip(4);
    entry.platform = r.since(platform);
    entry.skin = try .read(r);
    entry.tail = (try r.take(2))[0..2];
    try r.skip(5);
    return entry;
}

/// 1.16.100 takes additions and removals in separate packets. Emit runs
/// in wire order so a remove followed by an add leaves the player listed.
pub fn playerList(c: *Ctx, r: *Reader) Error!void {
    var remaining = try r.count(18);
    if (remaining == 0) {
        var w = try c.begin(63, 2);
        try w.byte(0);
        try w.vu32(0);
        return c.send(&w);
    }
    while (remaining != 0) {
        var end = r.*;
        const first = try listEntry(&end);
        var capacity = 6 + end.pos - r.pos + if (first.add) first.skin.slack() else 0;
        var count: u32 = 1;
        while (count < remaining) : (count += 1) {
            var next = end;
            const entry = try listEntry(&next);
            if (entry.add != first.add) break;
            capacity += next.pos - end.pos + if (entry.add) entry.skin.slack() else 0;
            end = next;
        }

        var w = try c.begin(63, capacity);
        try w.byte(@intFromBool(!first.add));
        try w.vu32(count);
        var entries = r.*;
        for (0..count) |_| {
            const entry = try listEntry(&entries);
            try w.raw(entry.uuid);
            if (!entry.add) continue;
            try w.raw(entry.who);
            try w.raw(entry.platform);
            try entry.skin.write(&w);
            try w.raw(entry.tail);
        }
        if (first.add) {
            entries = r.*;
            for (0..count) |_| try w.boolean((try listEntry(&entries)).skin.trusted);
        }
        try c.send(&w);
        r.* = end;
        remaining -= count;
    }
}

pub fn setScore(c: *Ctx, r: *Reader) Error!void {
    var remaining = try r.count(4);
    if (remaining == 0) {
        var w = try c.begin(108, 2);
        try w.byte(0);
        try w.vu32(0);
        return c.send(&w);
    }
    while (remaining != 0) {
        var end = r.*;
        const removing = try scoreEntry(&end, null);
        var count: u32 = 1;
        while (count < remaining) : (count += 1) {
            var next = end;
            if (try scoreEntry(&next, null) != removing) break;
            end = next;
        }
        // Removing a score adds four bytes for the score value.
        const capacity = end.pos - r.pos + 6 + if (removing) @as(usize, count) * 4 else 0;
        var w = try c.begin(108, capacity);
        try w.byte(@intFromBool(removing));
        try w.vu32(count);
        for (0..count) |_| _ = try scoreEntry(r, &w);
        try c.send(&w);
        remaining -= count;
    }
}

/// Reads one score entry, writes its 1.16.100 form and says whether it removes.
fn scoreEntry(r: *Reader, out: ?*wire.Writer) Error!bool {
    const kind = try r.vu32();
    _ = try r.str();
    const id = try r.vi64();
    var sink_buf: [0]u8 = undefined;
    var none: wire.Writer = .init(&sink_buf);
    const w = out orelse &none;
    const quiet = out == null;
    switch (kind) {
        0 => {
            const objective: []const u8 = if (try r.boolean()) try r.str() else "";
            if (!quiet) {
                try w.vi64(id);
                try w.str(objective);
                try w.int(i32, 0);
            }
            return true;
        },
        1, 2 => {
            const objective = try r.str();
            const score = try r.int(i32);
            const entity = try r.vi64();
            if (!quiet) {
                try w.vi64(id);
                try w.str(objective);
                try w.int(i32, score);
                try w.byte(@intCast(kind));
                try w.vi64(entity);
            }
        },
        3 => {
            const objective = try r.str();
            const score = try r.int(i32);
            const name = try r.str();
            if (!quiet) {
                try w.vi64(id);
                try w.str(objective);
                try w.int(i32, score);
                try w.byte(3);
                try w.str(name);
            }
        },
        else => return error.Malformed,
    }
    return false;
}

const item = @import("item.zig");

pub fn updateBlock(c: *Ctx, p: Pipe) Error!void {
    try blockPos(p);
    try p.w.vu32(c.session.blockToOld(try p.r.vu32()));
    _ = try p.vu32();
    _ = try p.vu32();
}

pub fn updateBlockSynced(c: *Ctx, p: Pipe) Error!void {
    try updateBlock(c, p);
    try p.w.vi64(@bitCast(try p.r.vu64()));
    _ = try p.vu64();
}

/// 1.16.100 has no batched block update: each entry becomes a packet of its own.
pub fn updateSubChunkBlocks(c: *Ctx, r: *Reader) Error!void {
    _ = try r.vi32();
    _ = try r.vi32();
    _ = try r.vi32();
    for (0..2) |layer| {
        for (0..try r.count(7)) |_| {
            const position = r.pos;
            _ = try r.vi32();
            _ = try r.vi32();
            _ = try r.vi32();
            var at: Reader = .init(r.since(position));
            const block = try r.vu32();
            const flags = try r.vu32();
            const entity = try r.vu64();
            const kind = try r.vu32();
            const synced = entity != 0 or kind != 0;
            var w = try c.begin(if (synced) 110 else 21, 64);
            try blockPos(.{ .r = &at, .w = &w });
            try w.vu32(c.session.blockToOld(block));
            try w.vu32(flags);
            try w.vu32(@intCast(layer));
            if (synced) {
                try w.vi64(@bitCast(entity));
                try w.vu64(kind);
            }
            try c.send(&w);
        }
    }
}

/// An item 1.16.100 does not have is shown as an empty slot.
fn shownItem(c: *Ctx, p: Pipe, comptime native: item.Native, comptime old: item.Old) Error!void {
    if (!try item.convertDown(c.session, p.r, p.w, native, old)) c.stats.bump(.fallbacks);
}

pub fn mobEquipment(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    try shownItem(c, p, .instance, .stack);
    _ = try p.bytes(3);
}

pub fn mobArmourEquipment(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    for (0..4) |_| try shownItem(c, p, .instance, .stack);
}

pub fn inventoryContent(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vu32();
    for (0..try p.vu32()) |_| try shownItem(c, p, .instance, .instance);
}

pub fn inventorySlot(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vu32();
    _ = try p.vu32();
    if (try p.r.boolean()) {
        _ = try p.r.byte();
        if (try p.r.boolean()) try p.r.skip(4);
    }
    if (try p.r.boolean()) _ = try item.Stack.read(p.r, .instance);
    try shownItem(c, p, .instance, .instance);
}

pub fn creativeContent(c: *Ctx, r: *Reader) Error!void {
    for (0..try r.count(3)) |_| {
        try r.skip(1);
        _ = try r.str();
        _ = try item.Stack.read(r, .stack);
    }
    const count = try r.count(8);
    const input = r.rest();
    // Items 1.16.100 lacks are left out, so the count comes from a first pass
    var kept: u32 = 0;
    var scan: Reader = .init(input);
    for (0..count) |_| {
        _ = try scan.vu32();
        const stack = try item.Stack.read(&scan, .stack);
        _ = try scan.vu32();
        if (stack.id != 0 and c.session.itemToOld(stack.id, stack.meta, stack.block) == null) continue;
        kept += 1;
    }
    var w = try c.begin(145, input.len + 16);
    try w.vu32(kept);
    scan = .init(input);
    for (0..count) |_| {
        const handle = try scan.vu32();
        const stack = try item.Stack.read(&scan, .stack);
        _ = try scan.vu32();
        if (stack.id != 0 and c.session.itemToOld(stack.id, stack.meta, stack.block) == null) continue;
        try w.vu32(handle);
        _ = try item.down(c.session, &stack, &w, .stack);
    }
    try c.send(&w);
}

pub fn animate(_: *Ctx, p: Pipe) Error!void {
    const action = try p.r.byte();
    try p.w.vi32(action);
    _ = try p.vu64();
    const value = try p.r.take(4);
    // Only rowing carries a value
    if (action & 0x80 != 0) try p.w.raw(value);
    if (try p.r.boolean()) _ = try p.r.str();
    _ = try p.r.byte();
}

pub fn showStoreOffer(_: *Ctx, p: Pipe) Error!void {
    const offer = try p.r.take(16);
    if (std.mem.allEqual(u8, offer, 0)) try p.w.str("") else {
        try skins.uuidText(p.w, offer[0..16]);
    }
    // 1.16.100 only tells the marketplace from everything else
    try p.w.boolean(try p.r.byte() != 0);
}

pub fn photoTransfer(_: *Ctx, p: Pipe) Error!void {
    _ = try p.str();
    _ = try p.str();
    _ = try p.str();
}

pub fn positionTracking(_: *Ctx, p: Pipe) Error!void {
    _ = try p.byte();
    _ = try p.vi32();
    try p.nbt();
}

const Ability = struct {
    const build = 1 << 0;
    const mine = 1 << 1;
    const doors_and_switches = 1 << 2;
    const open_containers = 1 << 3;
    const attack_players = 1 << 4;
    const attack_mobs = 1 << 5;
    const operator_commands = 1 << 6;
    const teleport = 1 << 7;
    const flying = 1 << 9;
    const may_fly = 1 << 10;
    const muted = 1 << 15;
    const world_builder = 1 << 16;
    const no_clip = 1 << 17;
};

/// Abilities reach 1.16.100 as the adventure settings it had in their place.
pub const Abilities = struct {
    player: []const u8,
    permissions: u8,
    command_permissions: u8,
    flags: u32,
    actions: u32,

    pub fn read(r: *Reader) Error!Abilities {
        const player = try r.take(8);
        const permissions = try r.byte();
        const command_permissions = try r.byte();
        const layers = try r.count(22);
        var values: u32 = 0;
        for (0..layers) |_| {
            try r.skip(6);
            values |= try r.int(u32);
            try r.skip(12);
        }
        var flags: u32 = 0;
        var actions: u32 = 0;
        if (layers != 0) {
            if (values & (Ability.build | Ability.mine) == 0) flags |= 0x1;
            if (values & (Ability.doors_and_switches | Ability.open_containers | Ability.attack_players | Ability.attack_mobs) == 0) flags |= 0x2;
            if (values & Ability.may_fly != 0) flags |= 0x40;
            if (values & Ability.no_clip != 0) flags |= 0x80;
            if (values & Ability.world_builder != 0) flags |= 0x100;
            if (values & Ability.flying != 0) flags |= flying_flag;
            if (values & Ability.muted != 0) flags |= 0x400;
            if (values & (Ability.build | Ability.mine) == Ability.build | Ability.mine) actions |= 1 << 0;
            // The next six abilities and their 1.16.100 permissions are in the same order
            actions |= (values >> 2 & 0x3f) << 1;
        }
        return .{ .player = player, .permissions = permissions, .command_permissions = command_permissions, .flags = flags, .actions = actions };
    }

    pub fn write(self: *const Abilities, w: *wire.Writer, more_flags: u32) Error!void {
        try w.vu32(self.flags | more_flags);
        try w.vu32(self.command_permissions);
        try w.vu32(self.actions);
        try w.vu32(self.permissions);
        try w.vu32(0);
        try w.raw(self.player);
    }
};

/// Set in the adventure settings of a player who is flying
pub const flying_flag = 0x200;

pub fn updateAbilities(c: *Ctx, p: Pipe) Error!void {
    const abilities = try Abilities.read(p.r);
    // Automatic jumping is the player's own setting, which this flag must not
    // switch off
    try abilities.write(p.w, 0x20);
    if (std.mem.readInt(i64, abilities.player[0..8], .little) == c.session.own_id) {
        c.session.flying = abilities.flags & flying_flag != 0;
        c.session.pending.flags &= ~root.Pending.flight_flags;
    }
}

/// A map's picture and markers. 1.16.100 says up front, in one set of flags,
/// which parts follow; the native packet marks each part where it stands.
pub fn mapItemData(_: *Ctx, p: Pipe) Error!void {
    const r = p.r;
    const w = p.w;
    _ = try p.vi64();
    const dimension = try r.byte();
    const locked = try r.byte();
    for (0..3) |_| _ = try r.vi32();

    const texture = 2;
    const decoration = 4;
    const initialisation = 8;
    var flags: u32 = 0;
    const included = if (try r.boolean()) r.* else null;
    if (included != null) {
        flags |= initialisation;
        for (0..try r.count(1)) |_| _ = try r.vi64();
    }
    const scale: u8 = if (try r.boolean()) try r.byte() else 0;
    const tracked = if (try r.boolean()) r.* else null;
    if (tracked != null) {
        flags |= decoration;
        for (0..try r.count(6)) |_| {
            try r.skip(4);
            if (try r.boolean()) _ = try r.vi64();
            if (try r.boolean()) for (0..3) |_| {
                _ = try r.vi32();
            };
        }
    }
    const decorations = if (try r.boolean()) r.* else null;
    if (decorations != null) {
        for (0..try r.count(9)) |_| {
            try r.skip(4);
            _ = try r.str();
            try r.skip(4);
        }
    }
    var box: [4]i32 = @splat(0);
    for (&box) |*side| {
        if (try r.boolean()) side.* = try r.vi32();
    }
    const pixels = if (try r.boolean()) try r.count(4) else null;
    if (pixels != null) flags |= texture;

    try w.vu32(flags);
    try w.byte(dimension);
    try w.byte(locked);
    if (included) |at| {
        var list = at;
        const count = try list.count(1);
        try w.vu32(count);
        for (0..count) |_| try w.vi64(try list.vi64());
    }
    if (flags != 0) try w.byte(scale);
    if (tracked) |at| {
        var list = at;
        var count = try list.count(6);
        try w.vu32(count);
        for (0..count) |_| {
            const kind = try list.int(i32);
            try w.int(i32, kind);
            const entity = if (try list.boolean()) try list.vi64() else 0;
            var block: [3]i32 = @splat(0);
            if (try list.boolean()) for (&block) |*axis| {
                axis.* = try list.vi32();
            };
            switch (kind) {
                0 => try w.vi64(entity),
                1 => for (block) |axis| try w.vi32(axis),
                else => return error.Malformed,
            }
        }
        count = 0;
        if (decorations) |start| {
            list = start;
            count = try list.count(9);
        }
        try w.vu32(count);
        for (0..count) |_| {
            try w.raw(try list.take(4));
            try w.str(try list.str());
            try packedColour(w, (try list.take(4))[0..4]);
        }
    }
    if (pixels) |count| {
        for (box) |side| try w.vi32(side);
        try w.vu32(count);
        for (0..count) |_| try packedColour(w, (try r.take(4))[0..4]);
    }
}

/// A colour the native packet sends as blue, green, red, alpha, as the one
/// number 1.16.100 packs it into.
fn packedColour(w: *wire.Writer, bgra: *const [4]u8) Error!void {
    try w.vu32(@as(u32, bgra[2]) | @as(u32, bgra[1]) << 8 | @as(u32, bgra[0]) << 16 | @as(u32, bgra[3]) << 24);
}

const legacy_particle = 0x4000;
/// A particle the native protocol added in the middle of the numbering, which
/// moved every later one up by one.
const added_particle = 18;

/// An effect in the world. Some carry a block or an item in their data.
pub fn levelEvent(c: *Ctx, p: Pipe) Error!void {
    const native = try p.r.vi32();
    var kind = native;
    if (native > legacy_particle and native < 2 * legacy_particle) {
        const particle = native - legacy_particle;
        if (particle == added_particle) {
            c.skip = true;
            return;
        }
        if (particle > added_particle) kind -= 1;
    }
    try p.w.vi32(kind);
    _ = try p.bytes(12);
    const data: u32 = @bitCast(try p.r.vi32());
    const old: u32 = switch (native) {
        // A block breaking, and the dust of one
        2001, legacy_particle | 21 => c.session.blockToOld(data),
        // A block being hit: the face above the block
        2014 => data & 0xff000000 | c.session.blockToOld(data & 0xffffff),
        // An item breaking
        legacy_particle | 14 => blk: {
            const shown = c.session.itemToOld(@as(i16, @bitCast(@as(u16, @truncate(data >> 16)))), data & 0xffff, 0) orelse {
                c.skip = true;
                return;
            };
            break :blk @as(u32, @as(u16, @bitCast(@as(i16, @truncate(shown.id))))) << 16 | (shown.meta & 0xffff);
        },
        else => data,
    };
    try p.w.vi32(@bitCast(old));
}

const door_sounds = [_][]const u8{ "door.open", "door.close", "trapdoor.open", "trapdoor.close", "fence_gate.open", "fence_gate.close" };

/// A sound in the world. The native protocol names it; 1.16.100 numbers it,
/// and plays doors through a level event.
pub fn levelSoundEvent(c: *Ctx, r: *Reader) Error!void {
    const name = try r.str();
    const position = try r.take(12);
    const extra = try r.vi32();
    const entity = try r.str();
    const tail = try r.take(2);
    for (door_sounds) |door| {
        if (!std.mem.eql(u8, name, door)) continue;
        var w = try c.begin(25, 24);
        try w.vi32(1003);
        try w.raw(position);
        try w.vi32(0);
        return c.send(&w);
    }
    const number = sounds.number(name) orelse {
        c.skip = true;
        return;
    };
    var w = try c.begin(123, 32 + entity.len);
    try w.vu32(number);
    try w.raw(position);
    try w.vi32(soundData(c.session, name, extra, .clientbound).?);
    try w.str(entity);
    try w.raw(tail);
    try c.send(&w);
}

test "block sounds map signed hashes and preserve the no-block sentinel" {
    const shared: root.Shared = .{};
    var session: root.Session = .init(&shared);
    session.blocks.hashed = true;
    for (0..root.tables.blocks.native_count) |index| {
        const stock: u32 = @intCast(index);
        const hash: i32 = @bitCast(root.tables.blocks.hash(stock));
        if (hash >= -1) continue;
        try std.testing.expectEqual(@as(?i32, root.tables.blocks.toOld(stock).?), soundData(&session, "place", hash, .clientbound));
        try std.testing.expectEqual(@as(?i32, -1), soundData(&session, "place", -1, .clientbound));
        return;
    }
    return error.NoNegativeBlockHash;
}
