//! Re-encodes NBT between its two wire forms without building a tree: the
//! fixed-width little-endian form items carry natively, and the variable-length
//! network form 1.16.100 uses for the same data.
const std = @import("std");
const wire = @import("wire.zig");
const Reader = wire.Reader;
const Writer = wire.Writer;
const Error = wire.Error;

pub const Form = enum { little_endian, network };

/// Copies one named tag from `from` form to the other.
pub fn convert(r: *Reader, w: *Writer, comptime from: Form) Error!void {
    const tag = try r.byte();
    try w.byte(tag);
    if (tag == 0) return;
    try name(r, w, from);
    try payload(r, w, from, tag, 0);
}

fn name(r: *Reader, w: *Writer, comptime from: Form) Error!void {
    if (from == .little_endian) {
        try w.str(try r.take(try r.int(u16)));
    } else {
        const text = try r.str();
        if (text.len > std.math.maxInt(u16)) return error.Malformed;
        try w.int(u16, @intCast(text.len));
        try w.raw(text);
    }
}

fn length(r: *Reader, w: *Writer, comptime from: Form, min_each: usize) Error!usize {
    const n: i32 = if (from == .little_endian) try r.int(i32) else try r.vi32();
    if (n < 0 or @as(u64, @intCast(n)) * min_each > r.remaining()) return error.Malformed;
    if (from == .little_endian) try w.vi32(n) else try w.int(i32, n);
    return @intCast(n);
}

fn payload(r: *Reader, w: *Writer, comptime from: Form, tag: u8, depth: u32) Error!void {
    if (depth > wire.max_nbt_depth) return error.Malformed;
    switch (tag) {
        1 => try w.byte(try r.byte()),
        2 => try w.raw(try r.take(2)),
        3 => if (from == .little_endian) try w.vi32(try r.int(i32)) else try w.int(i32, try r.vi32()),
        4 => if (from == .little_endian) try w.vi64(try r.int(i64)) else try w.int(i64, try r.vi64()),
        5 => try w.raw(try r.take(4)),
        6 => try w.raw(try r.take(8)),
        7 => try w.raw(try r.take(try length(r, w, from, 1))),
        8 => try name(r, w, from),
        9 => {
            const kind = try r.byte();
            try w.byte(kind);
            const n = try length(r, w, from, if (kind == 0) 0 else 1);
            if (kind == 0) return;
            for (0..n) |_| try payload(r, w, from, kind, depth + 1);
        },
        10 => while (true) {
            const kind = try r.byte();
            try w.byte(kind);
            if (kind == 0) return;
            try name(r, w, from);
            try payload(r, w, from, kind, depth + 1);
        },
        11 => for (0..try length(r, w, from, if (from == .little_endian) 4 else 1)) |_| {
            if (from == .little_endian) try w.vi32(try r.int(i32)) else try w.int(i32, try r.vi32());
        },
        12 => for (0..try length(r, w, from, if (from == .little_endian) 8 else 1)) |_| {
            if (from == .little_endian) try w.vi64(try r.int(i64)) else try w.int(i64, try r.vi64());
        },
        else => return error.Malformed,
    }
}

/// Whether a block entity's field holds items. 1.16.100 reads item data in
/// its own older form, and a client has no use for what a container holds.
fn holdsItems(field: []const u8) bool {
    const eql = std.mem.eql;
    if (eql(u8, field, "Items") or eql(u8, field, "item") or eql(u8, field, "RecordItem") or eql(u8, field, "book") or eql(u8, field, "hasBook")) return true;
    return std.mem.startsWith(u8, field, "Item") and field.len <= 5;
}

/// Copies one block entity in the network encoding for a 1.16.100 client:
/// without the items it holds, and with a sign's text where that client looks
/// for it.
pub fn blockEntity(r: *Reader, w: *Writer) Error!void {
    if (try r.byte() != 10) return error.Malformed;
    try w.byte(10);
    try w.str(try r.str());
    var front_text: ?[]const u8 = null;
    var has_text = false;
    while (true) {
        const start = r.pos;
        const tag = try r.byte();
        if (tag == 0) break;
        const field = try r.str();
        const value = r.pos;
        try r.skipNbtPayload(tag, 1);
        if (tag == 10 and std.mem.eql(u8, field, "FrontText")) {
            front_text = r.data[value..r.pos];
            continue;
        }
        if (tag == 10 and std.mem.eql(u8, field, "BackText")) continue;
        if (holdsItems(field)) continue;
        if (tag == 8 and std.mem.eql(u8, field, "Text")) has_text = true;
        try w.raw(r.since(start));
    }
    // Signs gained a second side, and their text moved into one compound per side
    if (front_text) |side| if (!has_text) {
        var at: Reader = .init(side);
        while (true) {
            const tag = try at.byte();
            if (tag == 0) break;
            const field = try at.str();
            if (tag == 8 and std.mem.eql(u8, field, "Text")) {
                try w.byte(8);
                try w.str("Text");
                try w.str(try at.str());
                break;
            }
            try at.skipNbtPayload(tag, 2);
        }
    };
    try w.byte(0);
}

test "a block entity loses its items and a sign keeps its text" {
    // {"": {"id": "Sign", "Items": [], "FrontText": {"Lit": 1b, "Text": "hi"}, "x": 3i}}
    const in = [_]u8{ 10, 0 } ++
        [_]u8{ 8, 2, 'i', 'd', 4, 'S', 'i', 'g', 'n' } ++
        [_]u8{ 9, 5, 'I', 't', 'e', 'm', 's', 0, 0 } ++
        [_]u8{ 10, 9 } ++ "FrontText".* ++ [_]u8{ 1, 3, 'L', 'i', 't', 1 } ++ [_]u8{ 8, 4, 'T', 'e', 'x', 't', 2, 'h', 'i', 0 } ++
        [_]u8{ 3, 1, 'x', 6 } ++ [_]u8{0};
    const want = [_]u8{ 10, 0 } ++
        [_]u8{ 8, 2, 'i', 'd', 4, 'S', 'i', 'g', 'n' } ++
        [_]u8{ 3, 1, 'x', 6 } ++
        [_]u8{ 8, 4, 'T', 'e', 'x', 't', 2, 'h', 'i' } ++ [_]u8{0};
    var r: Reader = .init(&in);
    var buf: [64]u8 = undefined;
    var w: Writer = .init(&buf);
    try blockEntity(&r, &w);
    try std.testing.expect(r.done());
    try std.testing.expectEqualSlices(u8, &want, w.written());
}

test "a compound survives both directions" {
    // {"": {"a": 5i, "s": "hi", "l": [1b, 2b], "n": {"x": -3L}}}
    const le = [_]u8{ 10, 0, 0 } ++
        [_]u8{ 3, 1, 0, 'a', 5, 0, 0, 0 } ++
        [_]u8{ 8, 1, 0, 's', 2, 0, 'h', 'i' } ++
        [_]u8{ 9, 1, 0, 'l', 1, 2, 0, 0, 0, 1, 2 } ++
        [_]u8{ 10, 1, 0, 'n', 4, 1, 0, 'x' } ++ [_]u8{ 0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff } ++ [_]u8{0} ++
        [_]u8{0};
    var net_buf: [128]u8 = undefined;
    var r: Reader = .init(&le);
    var w: Writer = .init(&net_buf);
    try convert(&r, &w, .little_endian);
    try std.testing.expect(r.done());
    var check: Reader = .init(w.written());
    try check.skipNbt();
    try std.testing.expect(check.done());

    var back_buf: [128]u8 = undefined;
    var r2: Reader = .init(w.written());
    var w2: Writer = .init(&back_buf);
    try convert(&r2, &w2, .network);
    try std.testing.expectEqualSlices(u8, &le, w2.written());
}

test "truncated and oversized NBT is refused" {
    var buf: [64]u8 = undefined;
    var w: Writer = .init(&buf);
    var r: Reader = .init(&.{ 10, 0, 0, 7, 0, 0, 0xff, 0xff, 0xff, 0x7f });
    try std.testing.expectError(error.Malformed, convert(&r, &w, .little_endian));
    r = .init(&.{ 10, 0, 0, 3 });
    w = .init(&buf);
    try std.testing.expectError(error.Malformed, convert(&r, &w, .little_endian));
}
