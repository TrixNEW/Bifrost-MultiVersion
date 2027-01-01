//! Item stacks. The native protocol numbers items by the backend's registry
//! and carries block items as a block state; 1.16.100 numbers them by its own
//! table and carries block variants as metadata.
const std = @import("std");
const wire = @import("../wire.zig");
const nbt = @import("../nbt.zig");
const tables = @import("tables.zig");
const root = @import("root.zig");
const Session = root.Session;
const Reader = wire.Reader;
const Writer = wire.Writer;
const Error = wire.Error;

/// How the native side frames a stack.
pub const Native = enum {
    /// A bare stack: the ID as a variable-length integer
    stack,
    /// A stack in an inventory: a 16-bit ID and an optional stack network ID
    instance,
};

/// How 1.16.100 frames a stack.
pub const Old = enum {
    /// A bare stack
    stack,
    /// A stack led by its stack network ID
    instance,
};

/// A native stack as read off the wire, its user data still in native form.
pub const Stack = struct {
    id: i32 = 0,
    count: u16 = 0,
    meta: u32 = 0,
    net_id: i32 = 0,
    block: i32 = 0,
    extra: []const u8 = &.{},

    pub fn read(r: *Reader, comptime form: Native) Error!Stack {
        var stack: Stack = .{};
        stack.id = if (form == .instance) try r.int(i16) else try r.vi32();
        stack.count = try r.int(u16);
        stack.meta = try r.vu32();
        if (form == .instance) {
            if (try r.boolean()) stack.net_id = try r.vi32();
            stack.block = @bitCast(try r.vu32());
        } else stack.block = try r.vi32();
        stack.extra = try r.str();
        return stack;
    }
};

/// Writes the 1.16.100 form of a native stack. Returns false, having written
/// an empty stack, when 1.16.100 has no such item.
pub fn down(s: *Session, stack: *const Stack, w: *Writer, comptime form: Old) Error!bool {
    if (stack.id == 0) {
        if (form == .instance) try w.vi32(stack.net_id);
        try w.vi32(0);
        return true;
    }
    const mapped = s.itemToOld(stack.id, stack.meta, stack.block) orelse {
        // A hidden stack takes its network ID with it, as an empty slot has none
        if (form == .instance) try w.vi32(0);
        try w.vi32(0);
        return false;
    };
    if (form == .instance) try w.vi32(stack.net_id);
    try w.vi32(mapped.id);
    try w.vi32((@as(i32, @as(i16, @truncate(@as(i64, mapped.meta)))) << 8) | (stack.count & 0xff));

    var extra: Reader = .init(stack.extra);
    const marker = try extra.int(i16);
    if (marker == -1) {
        if (try extra.byte() != 1) return error.Malformed;
        try w.int(i16, -1);
        try w.byte(1);
        try nbt.convert(&extra, w, .little_endian);
    } else if (marker == 0) {
        try w.int(i16, 0);
    } else return error.Malformed;
    inline for (0..2) |_| {
        const count = try extra.int(u32);
        if (count > extra.remaining() / 2) return error.Malformed;
        try w.vi32(@intCast(count));
        for (0..count) |_| try w.str(try extra.take(try extra.int(u16)));
    }
    if (mapped.id == tables.items.old_shield) try w.vi64(0);
    return true;
}

/// Reads one native stack and writes its 1.16.100 form.
pub fn convertDown(s: *Session, r: *Reader, w: *Writer, comptime native: Native, comptime old: Old) Error!bool {
    const stack = try Stack.read(r, native);
    return down(s, &stack, w, old);
}

fn writeEmpty(w: *Writer, comptime form: Native, net_id: i32) Error!void {
    if (form == .instance) try w.int(i16, 0) else try w.vi32(0);
    try w.int(u16, 0);
    try w.vu32(0);
    if (form == .instance) {
        try w.boolean(net_id != 0);
        if (net_id != 0) try w.vi32(net_id);
        try w.vu32(0);
    } else try w.vi32(0);
    try w.vu32(0);
}

/// Reads one 1.16.100 stack and writes its native form. Returns false, having
/// written nothing, when the item has no native counterpart.
pub fn convertUp(s: *Session, r: *Reader, w: *Writer, comptime old: Old, comptime native: Native) Error!bool {
    const net_id: i32 = if (old == .instance) try r.vi32() else 0;
    const id = try r.vi32();
    if (id == 0) {
        try writeEmpty(w, native, net_id);
        return true;
    }
    const aux = try r.vi32();
    const count: u16 = @intCast(aux & 0xff);
    const meta: u16 = @truncate(@as(u32, @bitCast(aux >> 8)));

    const marker = try r.int(i16);
    var nbt_bytes: []const u8 = &.{};
    var nbt_form: nbt.Form = .network;
    if (marker == -1) {
        if (try r.byte() != 1) return error.Malformed;
        nbt_bytes = try r.nbt();
    } else if (marker > 0) {
        const start = r.pos;
        try r.skipNbtLe();
        nbt_bytes = r.since(start);
        nbt_form = .little_endian;
    } else if (marker != 0) return error.Malformed;
    const lists = r.pos;
    inline for (0..2) |_| {
        const n = try r.vi32();
        if (n < 0 or n > r.remaining()) return error.Malformed;
        for (0..@intCast(n)) |_| _ = try r.str();
    }
    var strings: Reader = .init(r.since(lists));
    if (id == tables.items.old_shield) _ = try r.vi64();

    const mapped = s.itemToNative(id, meta) orelse return false;
    if (native == .instance) try w.int(i16, @intCast(mapped.id)) else try w.vi32(mapped.id);
    try w.int(u16, count);
    try w.vu32(mapped.meta);
    if (native == .instance) {
        try w.boolean(net_id != 0);
        if (net_id != 0) try w.vi32(net_id);
        try w.vu32(mapped.block);
    } else try w.vi32(@bitCast(mapped.block));

    const prefix = try w.room(5);
    const start = w.pos;
    if (nbt_bytes.len != 0) {
        try w.int(i16, -1);
        try w.byte(1);
        var tree: Reader = .init(nbt_bytes);
        if (nbt_form == .network) try nbt.convert(&tree, w, .network) else try w.raw(nbt_bytes);
    } else try w.int(i16, 0);
    inline for (0..2) |_| {
        const n: u32 = @intCast(try strings.vi32());
        try w.int(u32, n);
        for (0..n) |_| {
            const text = try strings.str();
            if (text.len > std.math.maxInt(u16)) return error.Malformed;
            try w.int(u16, @intCast(text.len));
            try w.raw(text);
        }
    }
    if (mapped.id == tables.items.native_shield) try w.int(i64, 0);
    closePrefix(w, prefix, start);
    return true;
}

/// Fills in the length of what was written since `start`, in front of it, and
/// closes the gap a short length leaves.
pub fn closePrefix(w: *Writer, prefix: []u8, start: usize) void {
    const len: u32 = @intCast(w.pos - start);
    var head: Writer = .init(prefix);
    head.vu32(len) catch unreachable;
    const gap = prefix.len - head.pos;
    if (gap != 0) {
        std.mem.copyForwards(u8, w.buf[start - gap .. w.pos - gap], w.buf[start..w.pos]);
        w.pos -= gap;
    }
}
