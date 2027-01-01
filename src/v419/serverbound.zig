//! 1.16.100 packets on their way to a native backend.
const std = @import("std");
const wire = @import("../wire.zig");
const root = @import("root.zig");
const item = @import("item.zig");
const sounds = @import("sounds.zig");
const cb = @import("clientbound.zig");
const Ctx = root.R.Ctx;
const Pipe = wire.Pipe;
const Reader = wire.Reader;
const Error = wire.Error;

/// A block position, whose height 1.16.100 sent unsigned.
pub fn blockPos(p: Pipe) Error!void {
    _ = try p.vi32();
    try p.w.vi32(@bitCast(try p.r.vu32()));
    _ = try p.vi32();
}

const pack_responses = [_][]const u8{ "cancel", "downloading", "downloadingfinished", "resourcepackstackfinished" };

pub fn resourcePackClientResponse(_: *Ctx, p: Pipe) Error!void {
    const response = try p.r.byte();
    if (response == 0 or response > pack_responses.len) return error.Malformed;
    try p.w.vu32(response - 1);
    try p.w.str(pack_responses[response - 1]);
    const count = try p.r.int(u16);
    // Only a request for packs names any
    const wanted = response == 2;
    if (wanted) try p.w.vu32(count);
    for (0..count) |_| {
        const pack = try p.r.str();
        if (wanted) try p.w.str(pack);
    }
}

pub fn text(_: *Ctx, p: Pipe) Error!void {
    const kind = try p.r.byte();
    try p.w.boolean(try p.r.boolean());
    const category: u8 = switch (kind) {
        0, 5, 6, 9, 10, 11 => 0,
        1, 7, 8 => 1,
        2, 3, 4 => 2,
        else => return error.Malformed,
    };
    try p.w.byte(category);
    try p.w.byte(kind);
    switch (category) {
        0 => _ = try p.str(),
        1 => {
            _ = try p.str();
            _ = try p.str();
        },
        else => {
            _ = try p.str();
            for (0..try p.vu32()) |_| _ = try p.str();
            try p.w.boolean(false);
        },
    }
    _ = try p.str();
    _ = try p.str();
    try p.w.boolean(false);
}

pub fn movePlayer(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    _ = try p.bytes(24);
    const mode = try p.byte();
    _ = try p.byte();
    _ = try p.vu64();
    try p.w.boolean(mode == 2);
    if (mode == 2) _ = try p.bytes(8);
    _ = try p.vu64();
}

/// The event whose data names the item being eaten.
const actor_event_feed = 57;

pub fn actorEvent(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    const event = try p.byte();
    const data = try p.r.vi32();
    if (event == actor_event_feed) {
        const bits: u32 = @bitCast(data);
        const id: i16 = @bitCast(@as(u16, @truncate(bits >> 16)));
        const mapped = c.session.itemToNative(id, bits & 0xffff) orelse {
            c.skip = true;
            return;
        };
        try p.w.vi32(@bitCast(@as(u32, @as(u16, @bitCast(@as(i16, @truncate(mapped.id))))) << 16 | (bits & 0xffff)));
    } else try p.w.vi32(data);
    try p.w.boolean(false);
}

pub fn mobEquipment(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    if (!try item.convertUp(c.session, p.r, p.w, .stack, .instance)) {
        c.skip = true;
        return;
    }
    _ = try p.bytes(3);
}

pub fn interact(_: *Ctx, p: Pipe) Error!void {
    const action = try p.byte();
    _ = try p.vu64();
    // Leaving a vehicle and pointing at an entity say where
    const placed = action == 3 or action == 4;
    try p.w.boolean(placed);
    if (placed) _ = try p.bytes(12);
}

pub fn actorPickRequest(_: *Ctx, p: Pipe) Error!void {
    _ = try p.bytes(9);
    try p.w.boolean(false);
}

/// Player actions a native client reports as flags of its next input packet,
/// and the number of the flag.
fn inputFlag(action: i32) ?u6 {
    return switch (action) {
        8 => 31, // jump
        9 => 25, // start sprinting
        10 => 26, // stop sprinting
        11 => 27, // start sneaking
        12 => 28, // stop sneaking
        15 => 32, // start gliding
        16 => 33, // stop gliding
        21 => 29, // start swimming
        22 => 30, // stop swimming
        23 => 56, // start spin attack
        24 => 57, // stop spin attack
        else => null,
    };
}

/// The client's own settings, which it sends to start or stop flying. The
/// native client puts that in its input packet, and the rest is the server's
/// to decide.
pub fn adventureSettings(c: *Ctx, p: Pipe) Error!void {
    const flying = try p.r.vu32() & cb.flying_flag != 0;
    for (0..4) |_| _ = try p.r.vu32();
    try p.r.skip(8);
    c.skip = true;
    if (flying == c.session.flying) return;
    c.session.flying = flying;
    const start = 1 << 42;
    const stop = 1 << 43;
    const pending = &c.session.pending.flags;
    pending.* = pending.* & ~@as(u64, start | stop) | @as(u64, if (flying) start else stop);
}

/// Whether an action is a step of breaking a block.
fn breakingAction(action: i32) bool {
    return switch (action) {
        0, 1, 2, 18, 26, 27 => true,
        else => false,
    };
}

pub fn playerAction(c: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    const action = try p.r.vi32();
    const x = try p.r.vi32();
    const y: i32 = @bitCast(try p.r.vu32());
    const z = try p.r.vi32();
    const face = try p.r.vi32();
    if (inputFlag(action)) |flag| {
        c.session.pending.flags |= @as(u64, 1) << flag;
        c.skip = true;
        return;
    }
    if (c.session.input_carries_breaking and breakingAction(action)) {
        const pending = &c.session.pending;
        // A client cannot break this many blocks in one tick; the rest would
        // only make the input packet grow without bound
        if (pending.breaking_len < pending.breaking.len) {
            pending.breaking[pending.breaking_len] = .{ .action = action, .x = x, .y = y, .z = z, .face = face };
            pending.breaking_len += 1;
        }
        c.skip = true;
        return;
    }
    try p.w.vi32(action);
    // Once as the block and once as where the action ended up
    inline for (0..2) |_| {
        try p.w.vi32(x);
        try p.w.vi32(y);
        try p.w.vi32(z);
    }
    try p.w.vi32(face);
}

pub fn animate(_: *Ctx, p: Pipe) Error!void {
    const action: u8 = @truncate(@as(u32, @bitCast(try p.r.vi32())));
    try p.w.byte(action);
    _ = try p.vu64();
    // Only rowing carries a value
    if (action & 0x80 != 0) _ = try p.bytes(4) else try p.w.int(u32, 0);
    try p.w.boolean(false);
    try p.w.byte(0);
}

pub fn containerClose(c: *Ctx, p: Pipe) Error!void {
    const window = try p.byte();
    try p.w.byte(if (window == c.session.window) c.session.window_kind else 0);
    _ = try p.byte();
}

pub fn blockActorData(_: *Ctx, p: Pipe) Error!void {
    try blockPos(p);
    try p.nbt();
}

pub fn mapInfoRequest(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vi64();
    try p.w.int(u32, 0);
}

pub fn requestChunkRadius(_: *Ctx, p: Pipe) Error!void {
    const radius = try p.vi32();
    try p.w.byte(@truncate(@as(u32, @bitCast(radius))));
}

pub fn bossEvent(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vi64();
    const kind = try p.r.vu32();
    if (kind > 7) return error.Malformed;
    try p.w.byte(@intCast(kind));
    var title: []const u8 = "";
    var health: []const u8 = &.{ 0, 0, 0, 0 };
    var colour: u32 = 0;
    var overlay: u32 = 0;
    switch (kind) {
        0 => {
            title = try p.r.str();
            health = try p.r.take(4);
            try p.r.skip(2);
            colour = try p.r.vu32();
            overlay = try p.r.vu32();
        },
        1, 3 => _ = try p.r.vi64(),
        2 => {},
        4 => health = try p.r.take(4),
        5 => title = try p.r.str(),
        6 => {
            try p.r.skip(2);
            colour = try p.r.vu32();
            overlay = try p.r.vu32();
        },
        else => {
            colour = try p.r.vu32();
            overlay = try p.r.vu32();
        },
    }
    try p.w.str(title);
    try p.w.str("");
    try p.w.raw(health);
    try p.w.byte(@truncate(colour));
    try p.w.byte(@truncate(overlay));
}

pub fn commandRequest(_: *Ctx, p: Pipe) Error!void {
    _ = try p.str();
    const origin = try p.r.vu32();
    if (origin >= cb.command_origins.len) return error.Malformed;
    try p.w.str(cb.command_origins[origin]);
    _ = try p.bytes(16);
    _ = try p.str();
    // Only a developer console or a test names the player
    try p.w.int(i64, if (origin == 3 or origin == 4) try p.r.vi64() else 0);
    _ = try p.byte();
    try p.w.str("");
}

pub fn commandBlockUpdate(_: *Ctx, p: Pipe) Error!void {
    if (try p.boolean()) {
        try blockPos(p);
        _ = try p.vu32();
        _ = try p.bytes(2);
    } else _ = try p.vu64();
    _ = try p.str();
    _ = try p.str();
    _ = try p.str();
    try p.w.str("");
    _ = try p.bytes(6);
    try p.w.boolean(false);
}

pub fn structureBlockUpdate(_: *Ctx, p: Pipe) Error!void {
    try blockPos(p);
    _ = try p.str();
    try p.w.boolean(false);
    _ = try p.str();
    _ = try p.bytes(2);
    _ = try p.vi32();
    try structureSettings(p);
    try p.w.byte(@truncate(@as(u32, @bitCast(try p.r.vi32()))));
    _ = try p.byte();
    try p.w.boolean(false);
    try p.w.boolean(false);
}

pub fn npcRequest(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    _ = try p.byte();
    _ = try p.str();
    _ = try p.byte();
    try p.w.str("");
}

pub fn modalFormResponse(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu32();
    const response = try p.r.str();
    // 1.16.100 answers a closed form with the JSON null
    if (std.mem.eql(u8, std.mem.trim(u8, response, " \t\r\n"), "null")) {
        try p.w.boolean(false);
        try p.w.boolean(true);
        try p.w.byte(0);
    } else {
        try p.w.boolean(true);
        try p.w.str(response);
        try p.w.boolean(false);
    }
}

pub fn levelSoundEvent(c: *Ctx, p: Pipe) Error!void {
    const sound = try p.r.vu32();
    if (sound >= sounds.names.len) return error.Malformed;
    const name = sounds.names[sound];
    try p.w.str(name);
    _ = try p.bytes(12);
    const extra = try p.r.vi32();
    try p.w.vi32(cb.soundData(c.session, name, extra, .serverbound) orelse {
        c.skip = true;
        return;
    });
    _ = try p.str();
    _ = try p.bytes(2);
    try p.w.int(i64, 0);
    try p.w.boolean(false);
}

pub fn lecternUpdate(_: *Ctx, p: Pipe) Error!void {
    _ = try p.bytes(2);
    _ = try p.vi32();
    _ = try p.vi32();
    _ = try p.vi32();
    _ = try p.r.byte();
}

pub fn clientCacheBlobStatus(_: *Ctx, p: Pipe) Error!void {
    const misses = try p.r.vu32();
    const hits = try p.r.vu32();
    try p.w.vu32(misses);
    _ = try p.bytes(@as(usize, misses) * 8);
    try p.w.vu32(hits);
    _ = try p.bytes(@as(usize, hits) * 8);
}

pub fn emote(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu64();
    _ = try p.str();
    try p.w.vu32(0);
    try p.w.str("");
    try p.w.str("");
    _ = try p.byte();
}

pub fn anvilDamage(_: *Ctx, p: Pipe) Error!void {
    _ = try p.r.byte();
    try p.rest();
}

pub fn updatePlayerGameType(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vi32();
    _ = try p.vi64();
    try p.w.vu64(0);
}

/// How many input flags 1.16.100 had. The native ones of the same numbers
/// mean the same.
const old_input_flags = 25;

pub fn playerAuthInput(c: *Ctx, p: Pipe) Error!void {
    const look = try p.bytes(8);
    _ = try p.bytes(12);
    const move = try p.bytes(8);
    _ = try p.bytes(4);
    const pending = &c.session.pending;
    var flags = (try p.r.vu64() & ((1 << old_input_flags) - 1)) | pending.flags;
    if (pending.breaking_len != 0) flags |= 1 << 35;
    try p.w.vu32(@popCount(flags));
    var left = flags;
    while (left != 0) : (left &= left - 1) try p.w.vi32(@ctz(left));
    _ = try p.vu32();
    const play_mode = try p.vu32();
    // Only virtual reality says where the camera points
    const camera: []const u8 = if (play_mode == 4) try p.r.take(12) else &@as([12]u8, @splat(0));
    try p.w.vi32(0);
    try p.w.raw(look);
    _ = try p.vu64();
    _ = try p.bytes(12);
    try p.w.boolean(false);
    try p.w.boolean(false);
    try p.w.boolean(pending.breaking_len != 0);
    if (pending.breaking_len != 0) {
        try p.w.vu32(pending.breaking_len);
        for (pending.breaking[0..pending.breaking_len]) |step| {
            try p.w.vi32(step.action);
            // Only these steps name a block
            switch (step.action) {
                0, 1, 18, 26, 27 => {
                    try p.w.vi32(step.x);
                    try p.w.vi32(step.y);
                    try p.w.vi32(step.z);
                    try p.w.vi32(step.face);
                },
                else => {},
            }
        }
    }
    pending.* = .{};
    try p.w.boolean(false);
    try p.w.boolean(false);
    try p.w.raw(move);
    try p.w.raw(camera);
    try p.w.raw(move);
}

/// The settings of a structure block, shared by two packets.
fn structureSettings(p: Pipe) Error!void {
    _ = try p.str();
    _ = try p.bytes(2);
    try p.w.boolean(false);
    try blockPos(p);
    try blockPos(p);
    _ = try p.vi64();
    _ = try p.bytes(2);
    try p.w.byte(0);
    try p.w.int(u32, 0);
    _ = try p.bytes(20);
}

pub fn structureTemplateDataRequest(_: *Ctx, p: Pipe) Error!void {
    _ = try p.str();
    try blockPos(p);
    try structureSettings(p);
    _ = try p.byte();
}

pub fn updateBlock(c: *Ctx, p: Pipe) Error!void {
    try blockPos(p);
    try p.w.vu32(c.session.blockToNative(try p.r.vu32()) orelse {
        c.skip = true;
        return;
    });
    try p.rest();
}

/// 1.16.100 asks the server for its tick when it starts predicting movement.
/// The native protocol has no such exchange, so the answer comes from here:
/// the client's own time, which leaves its tick counter where it is.
pub fn tickSync(c: *Ctx, r: *Reader) Error!void {
    const asked = try r.take(8);
    var w = try c.begin(23, 16);
    try w.raw(asked);
    try w.raw(asked);
    try c.reply(&w);
}

pub fn playerSkin(_: *Ctx, p: Pipe) Error!void {
    _ = try p.bytes(16);
    try @import("skin.zig").up(p, 2);
    _ = try p.str();
    _ = try p.str();
    _ = try p.r.boolean();
}
