//! What a player does with items: transactions, which 1.16.100 still uses for
//! using and throwing things, and the stack requests it moves items with.
const std = @import("std");
const wire = @import("../wire.zig");
const root = @import("root.zig");
const item = @import("item.zig");
const tables = @import("tables.zig");
const sb = @import("serverbound.zig");
const Ctx = root.R.Ctx;
const Pipe = wire.Pipe;
const Reader = wire.Reader;
const Error = wire.Error;

/// An item a transaction names, or null when it has no native counterpart.
/// Such a transaction is not passed on: the backend could not check it.
fn stack(c: *Ctx, p: Pipe, net_id: i32) Error!?void {
    const old = try item.OldStack.read(p.r);
    if (!try item.up(c.session, &old, net_id, p.w, .instance)) return null;
}

const Source = struct {
    const container = 0;
    const world = 2;
    const unknown = 99999;
};

fn transactionAction(c: *Ctx, p: Pipe, with_ids: bool) Error!?void {
    const source = try p.vu32();
    const windowed = source == Source.container or source == Source.unknown;
    try p.w.boolean(windowed);
    if (windowed) try p.w.byte(@truncate(@as(u32, @bitCast(try p.r.vi32()))));
    try p.w.boolean(source == Source.world);
    if (source == Source.world) _ = try p.vu32();
    _ = try p.vu32();
    try stack(c, p, 0) orelse return null;
    // The new item's network ID trails it in 1.16.100 and sits inside it natively
    const old = try item.OldStack.read(p.r);
    const net_id = if (with_ids) try p.r.vi32() else 0;
    if (!try item.up(c.session, &old, net_id, p.w, .instance)) return null;
}

/// Using an item to break a block, and the player action a native client
/// reports that as.
const break_block = 2;
const predict_destroy_block = 26;

pub fn inventoryTransaction(c: *Ctx, p: Pipe) Error!void {
    const request = try p.vi32();
    // The native protocol only lists changed slots for a request numbered so
    const listed = request < -1 and request & 1 == 0;
    try p.w.boolean(listed);
    if (request != 0) {
        const count = try p.r.count(2);
        if (listed) try p.w.vu32(count);
        for (0..count) |_| {
            const container = try p.r.byte();
            const slots = try p.r.str();
            if (listed) {
                try p.w.byte(try nativeContainer(container));
                try p.w.str(slots);
            }
        }
    }
    const kind = try p.vu32();
    const with_ids = try p.r.boolean();
    for (0..try p.vu32()) |_| try transactionAction(c, p, with_ids) orelse {
        c.skip = true;
        return;
    };
    switch (kind) {
        0, 1 => {},
        // Using an item, on a block or on nothing
        2 => {
            const action = try p.r.vu32();
            if (action == break_block and c.session.input_carries_breaking) {
                const step: root.Pending.Breaking = .{
                    .action = predict_destroy_block,
                    .x = try p.r.vi32(),
                    .y = @bitCast(try p.r.vu32()),
                    .z = try p.r.vi32(),
                    .face = try p.r.vi32(),
                };
                _ = try p.r.vi32(); // Hotbar slot
                _ = try item.OldStack.read(p.r);
                try p.r.skip(24); // Player and click positions
                _ = try p.r.vu32(); // Block runtime ID
                if (!p.r.done()) return error.Malformed;
                c.session.pending.addBreaking(step);
                c.skip = true;
                return;
            }
            try p.w.vi32(@bitCast(action));
            try p.w.byte(0);
            try sb.blockPos(p);
            try p.w.byte(@truncate(@as(u32, @bitCast(try p.r.vi32()))));
            _ = try p.vi32();
            try p.w.byte(0);
            try stack(c, p, 0) orelse {
                c.skip = true;
                return;
            };
            _ = try p.bytes(24);
            const block = try p.r.vu32();
            // A click on nothing names no block
            if (block == 0 and action == 1) try p.w.vu32(0) else try p.w.vu32(c.session.blockToNative(block) orelse {
                c.skip = true;
                return;
            });
            try p.w.byte(0);
            try p.w.byte(0);
        },
        // Using an item on an entity, which is also how a player hits one
        3 => {
            _ = try p.vu64();
            try p.w.vi32(@bitCast(try p.r.vu32()));
            _ = try p.vi32();
            try p.w.byte(0);
            try stack(c, p, 0) orelse {
                c.skip = true;
                return;
            };
            _ = try p.bytes(24);
        },
        // Letting go of an item: a bow, or food
        4 => {
            try p.w.vi32(@bitCast(try p.r.vu32()));
            _ = try p.vi32();
            try stack(c, p, 0) orelse {
                c.skip = true;
                return;
            };
            _ = try p.bytes(12);
            try p.w.byte(0);
        },
        else => return error.Malformed,
    }
}

/// The native container numbers gained one, for the recipe book, that
/// 1.16.100 does not have.
const added_container = 21;
const first_new_container = 61; // Smithing template in the native protocol

fn nativeContainer(legacy: u8) Error!u8 {
    if (legacy == std.math.maxInt(u8)) return error.Malformed;
    return if (legacy >= added_container) legacy + 1 else legacy;
}

fn slot(p: Pipe) Error!void {
    try p.w.byte(try nativeContainer(try p.r.byte()));
    try p.w.boolean(false);
    _ = try p.byte();
    try p.w.int(i32, try p.r.vi32());
}

/// Each 1.16.100 stack request action's native number.
const native_action = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 9, 10, 12, 13, 14, 19, 20 };

fn requestedItem(p: Pipe) Error!void {
    const old = try item.OldStack.read(p.r);
    if (old.id == 0) {
        try p.w.vu32(0);
        try p.w.byte(0);
        try p.w.int(i16, 0);
        try p.w.vu32(0);
        try p.w.vu32(0);
        return;
    }
    const name = tables.items.oldName(old.id) orelse return error.Malformed;
    try p.w.vu32(1);
    try p.w.byte(1);
    try p.w.str(name);
    try p.w.vi32(old.meta);
    try p.w.int(i16, @intCast(old.count));
    try p.w.vu32(0);
    try old.writeExtra(p.w, std.mem.eql(u8, name, "minecraft:shield"));
}

pub fn itemStackRequest(_: *Ctx, p: Pipe) Error!void {
    for (0..try p.vu32()) |_| {
        _ = try p.vi32();
        for (0..try p.vu32()) |_| {
            const old = try p.r.byte();
            if (old >= native_action.len) return error.Malformed;
            const native = native_action[old];
            // The native protocol numbers the actions twice; the first count
            // leaves out two it no longer sends
            try p.w.vu32(if (native > 8) native - 2 else native);
            try p.w.byte(native);
            switch (old) {
                0, 1 => {
                    _ = try p.byte();
                    try slot(p);
                    try slot(p);
                },
                2 => {
                    try slot(p);
                    try slot(p);
                },
                3 => {
                    _ = try p.byte();
                    try slot(p);
                    _ = try p.byte();
                },
                4, 5 => {
                    _ = try p.byte();
                    try slot(p);
                },
                6 => _ = try p.byte(),
                7, 12 => {},
                8 => {
                    _ = try p.vi32();
                    _ = try p.vi32();
                },
                // Crafting: the recipe, made once
                9, 11 => {
                    _ = try p.vu32();
                    try p.w.byte(1);
                },
                10 => {
                    _ = try p.vu32();
                    try p.w.byte(1);
                    try p.w.vu32(0);
                },
                else => {
                    for (0..try p.vu32()) |_| try requestedItem(p);
                    _ = try p.byte();
                },
            }
        }
        // Text typed into an anvil, which 1.16.100 sends another way
        try p.w.vu32(0);
        try p.w.int(i32, 0);
    }
}

pub fn itemStackResponse(_: *Ctx, p: Pipe) Error!void {
    for (0..try p.vu32()) |_| {
        const status = try p.byte();
        _ = try p.vi32();
        const containers = if (try p.r.boolean()) try p.r.count(3) else 0;
        // 1.16.100 cannot distinguish dynamic containers or name the
        // recipe-book and newer slots. Never alias them to an old slot.
        const prefix: ?[]u8 = if (status == 0) try p.w.room(5) else null;
        const start = p.w.pos;
        var shown: u32 = 0;
        for (0..containers) |_| {
            const container = try p.r.byte();
            const dynamic = try p.r.boolean();
            if (dynamic) try p.r.skip(4);
            const slots = try p.r.count(6);
            const send = status == 0 and !dynamic and container != added_container and container < first_new_container;
            if (send) {
                shown += 1;
                try p.w.byte(if (container > added_container) container - 1 else container);
                try p.w.vu32(slots);
            }
            for (0..slots) |_| {
                const index = try p.r.byte();
                _ = try p.r.byte();
                const count = try p.r.byte();
                const net_id = if (try p.r.boolean()) try p.r.vi32() else 0;
                _ = try p.r.str();
                if (try p.r.boolean()) _ = try p.r.str();
                _ = try p.r.vi32();
                if (!send) continue;
                try p.w.byte(index);
                try p.w.byte(index);
                try p.w.byte(count);
                try p.w.vi32(net_id);
            }
        }
        if (prefix) |room| item.closePrefix(p.w, room, start, shown);
    }
}
