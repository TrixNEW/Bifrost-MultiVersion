//! The list of commands a player may type, which the client uses to complete
//! them. The native list gained chained subcommands and typed permission
//! names, and renumbered every argument type.
const std = @import("std");
const wire = @import("../wire.zig");
const root = @import("root.zig");
const Ctx = root.R.Ctx;
const Pipe = wire.Pipe;
const Error = wire.Error;

const permissions = [_][]const u8{ "any", "gamedirectors", "admin", "host", "owner", "internal" };

/// Argument types by native number, with the number 1.16.100 knows each by.
const argument_types = [_][2]u8{
    .{ 1, 1 },   .{ 3, 2 },   .{ 4, 3 },   .{ 5, 4 },   .{ 6, 5 },   .{ 7, 5 },
    .{ 8, 6 },   .{ 9, 6 },   .{ 10, 6 },  .{ 17, 14 }, .{ 56, 29 }, .{ 64, 37 },
    .{ 65, 37 }, .{ 67, 41 }, .{ 70, 43 }, .{ 74, 46 }, .{ 87, 53 },
};

const enumerated = 0x200000 | 0x1000000 | 0x4000000;

fn argumentType(native: u32) u32 {
    // An enumerated argument holds an index, not a type
    if (native & enumerated != 0) return native;
    for (argument_types) |pair| {
        if (native & 0xfffff == pair[0]) return native & ~@as(u32, 0xfffff) | pair[1];
    }
    return native;
}

fn strings(p: Pipe) Error!u32 {
    const count = try p.r.count(1);
    try p.w.vu32(count);
    for (0..count) |_| _ = try p.str();
    return count;
}

pub fn availableCommands(_: *Ctx, p: Pipe) Error!void {
    const r = p.r;
    const w = p.w;
    const values = try strings(p);
    for (0..try r.count(1)) |_| _ = try r.str();
    _ = try strings(p);

    var count = try r.count(2);
    try w.vu32(count);
    for (0..count) |_| {
        _ = try p.str();
        const indices = try r.count(4);
        try w.vu32(indices);
        // 1.16.100 sizes each index by how many values there are to point at
        for (0..indices) |_| {
            const index = try r.int(u32);
            if (values <= 0xff) try w.byte(@truncate(index)) else if (values <= 0xffff) try w.int(u16, @truncate(index)) else try w.int(u32, index);
        }
    }

    for (0..try r.count(2)) |_| {
        _ = try r.str();
        for (0..try r.count(2)) |_| {
            _ = try r.vu32();
            _ = try r.vu32();
        }
    }

    count = try r.count(11);
    try w.vu32(count);
    for (0..count) |_| {
        _ = try p.str();
        _ = try p.str();
        try w.byte(@truncate(try r.int(u16)));
        const permission = try r.str();
        const level: u8 = for (permissions, 0..) |name, i| {
            if (std.mem.eql(u8, permission, name)) break @intCast(i);
        } else return error.Malformed;
        try w.byte(level);
        _ = try p.bytes(4);
        try r.skip(@as(usize, try r.count(4)) * 4);
        const overloads = try r.count(2);
        try w.vu32(overloads);
        for (0..overloads) |_| {
            _ = try r.boolean();
            for (0..try p.vu32()) |_| {
                _ = try p.str();
                try w.int(u32, argumentType(try r.int(u32)));
                _ = try p.bytes(2);
            }
        }
    }

    count = try r.count(2);
    try w.vu32(count);
    for (0..count) |_| {
        _ = try p.str();
        _ = try strings(p);
    }
    count = try r.count(9);
    try w.vu32(count);
    for (0..count) |_| {
        _ = try p.bytes(8);
        _ = try p.str();
    }
}
