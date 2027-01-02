//! Forms: menus a server shows a player. The packet is the same in both
//! protocols, but the JSON inside it gained a newer shape that 1.16.100 does
//! not read, so that document is brought back to the old one.
const std = @import("std");
const wire = @import("../wire.zig");
const json = @import("../json.zig");
const root = @import("root.zig");
const Ctx = root.R.Ctx;
const Pipe = wire.Pipe;
const Writer = wire.Writer;
const Error = wire.Error;

pub fn request(_: *Ctx, p: Pipe) Error!void {
    _ = try p.vu32();
    const form = try p.r.str();
    // The length is not known before the form is written: leave room for the
    // longest one there can be and close the gap after
    const start = p.w.pos;
    const room = 5;
    _ = try p.w.room(room);
    downgrade(form, p.w) catch |err| switch (err) {
        // Not a form this can read: the client gets it as the backend sent it
        error.Invalid => {
            p.w.pos = start + room;
            try p.w.raw(form);
        },
        else => |e| return e,
    };
    const body = p.w.buf[start + room .. p.w.pos];
    p.w.pos = start;
    try p.w.vu32(@intCast(body.len));
    std.mem.copyForwards(u8, p.w.buf[p.w.pos..][0..body.len], body);
    p.w.pos += body.len;
}

fn downgrade(text: []const u8, w: *Writer) (json.Error || Error)!void {
    const form = try json.document(text);
    if (json.kind(form) != .object) return error.Invalid;
    const kind = json.find(form, "type") orelse return error.Invalid;
    if (json.kind(kind) != .string) return error.Invalid;
    if (json.is(json.inner(kind), "form")) {
        const elements = json.find(form, "elements") orelse return error.Invalid;
        if (json.kind(elements) != .array) return error.Invalid;
        return menu(form, elements, w);
    }
    if (json.is(json.inner(kind), "custom_form")) {
        const content = json.find(form, "content") orelse return error.Invalid;
        if (json.kind(content) != .array) return error.Invalid;
        return custom(form, content, w);
    }
    return error.Invalid;
}

fn stringMember(object: []const u8, key: []const u8) ?[]const u8 {
    const value = json.find(object, key) orelse return null;
    return if (json.kind(value) == .string) json.inner(value) else null;
}

/// Writes an object's members but for the keys named, and returns whether
/// any was written.
fn membersBut(object: []const u8, comptime skip: []const []const u8, w: *Writer, start_with_comma: bool) Error!bool {
    var any = start_with_comma;
    var walk: json.Walker = .init(object);
    members: while (walk.next()) |member| {
        inline for (skip) |key| {
            if (json.is(member.key, key)) continue :members;
        }
        if (any) try w.byte(',');
        any = true;
        try w.byte('"');
        try w.raw(member.key);
        try w.raw("\":");
        try w.raw(member.value);
    }
    return any;
}

/// A list of buttons. The newer shape mixes buttons with headings and text
/// in one list; 1.16.100 wants the buttons alone and one text above them.
fn menu(form: []const u8, elements: []const u8, w: *Writer) Error!void {
    try w.byte('{');
    const any = try membersBut(form, &.{ "elements", "content", "buttons" }, w, false);
    if (any) try w.byte(',');

    try w.raw("\"content\":\"");
    var body = false;
    if (stringMember(form, "content")) |text| {
        try w.raw(text);
        body = text.len != 0;
    }
    var walk: json.Walker = .init(elements);
    while (walk.next()) |element| {
        if (json.kind(element.value) != .object) continue;
        const kind = stringMember(element.value, "type") orelse continue;
        if (!json.is(kind, "header") and !json.is(kind, "label")) continue;
        const text = stringMember(element.value, "text") orelse continue;
        if (text.len == 0) continue;
        if (body) try w.raw("\\n");
        try w.raw(text);
        body = true;
    }

    try w.raw("\",\"buttons\":[");
    var first = true;
    walk = .init(elements);
    while (walk.next()) |element| {
        if (json.kind(element.value) != .object) continue;
        const kind = stringMember(element.value, "type") orelse continue;
        if (!json.is(kind, "button")) continue;
        if (!first) try w.byte(',');
        first = false;
        try w.byte('{');
        _ = try membersBut(element.value, &.{ "type", "tooltip" }, w, false);
        try w.byte('}');
    }
    try w.raw("]}");
}

/// A form of inputs. 1.16.100 has no headings, dividers or tooltips in one;
/// a heading or divider becomes a line of text so that the answers, which go
/// by position, still line up.
fn custom(form: []const u8, content: []const u8, w: *Writer) Error!void {
    try w.byte('{');
    const any = try membersBut(form, &.{"content"}, w, false);
    if (any) try w.byte(',');
    try w.raw("\"content\":[");
    var first = true;
    var walk: json.Walker = .init(content);
    while (walk.next()) |element| {
        if (!first) try w.byte(',');
        first = false;
        if (json.kind(element.value) != .object) {
            try w.raw(element.value);
            continue;
        }
        const kind = stringMember(element.value, "type") orelse "";
        if (json.is(kind, "divider")) {
            try w.raw("{\"type\":\"label\",\"text\":\"\"}");
        } else if (json.is(kind, "header")) {
            try w.raw("{\"type\":\"label\"");
            _ = try membersBut(element.value, &.{ "type", "tooltip" }, w, true);
            try w.byte('}');
        } else {
            try w.byte('{');
            _ = try membersBut(element.value, &.{"tooltip"}, w, false);
            try w.byte('}');
        }
    }
    try w.raw("]}");
}

fn expectDowngrade(want: []const u8, form: []const u8) !void {
    var buf: [512]u8 = undefined;
    var w: Writer = .init(&buf);
    try downgrade(form, &w);
    try std.testing.expectEqualStrings(want, w.written());
}

test "newer forms are brought back to the shape 1.16.100 reads" {
    try expectDowngrade(
        "{\"type\":\"form\",\"title\":\"T\",\"content\":\"a\\nH\\nL\",\"buttons\":[{\"text\":\"One\"},{\"text\":\"Two\",\"image\":{\"type\":\"path\",\"data\":\"x\"}}]}",
        "{\"type\":\"form\",\"title\":\"T\",\"content\":\"a\",\"elements\":[{\"type\":\"header\",\"text\":\"H\"},{\"type\":\"button\",\"text\":\"One\",\"tooltip\":\"t\"},{\"type\":\"divider\"},{\"type\":\"label\",\"text\":\"L\"},{\"text\":\"Two\",\"image\":{\"type\":\"path\",\"data\":\"x\"},\"type\":\"button\"},7]}",
    );
    try expectDowngrade(
        "{\"type\":\"custom_form\",\"title\":\"T\",\"content\":[{\"type\":\"label\",\"text\":\"H\"},{\"type\":\"label\",\"text\":\"\"},{\"type\":\"input\",\"text\":\"I\",\"default\":\"\"},3]}",
        "{\"type\":\"custom_form\",\"title\":\"T\",\"content\":[{\"type\":\"header\",\"text\":\"H\"},{\"type\":\"divider\"},{\"type\":\"input\",\"text\":\"I\",\"tooltip\":\"t\",\"default\":\"\"},3]}",
    );
    var buf: [64]u8 = undefined;
    var w: Writer = .init(&buf);
    // The old shapes, and anything that is not a form, are left alone
    for ([_][]const u8{ "{\"type\":\"form\",\"buttons\":[]}", "{\"type\":\"modal\"}", "not json", "[]", "{\"type\":1}" }) |form| {
        try std.testing.expectError(error.Invalid, downgrade(form, &w));
    }
}
