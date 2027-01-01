//! Player skins. The native layout was reordered and typed since 1.16.100,
//! which also wants its flags ahead of fields the native form sends first, so
//! a skin is read into borrowed slices and then written out.
const std = @import("std");
const wire = @import("../wire.zig");
const Reader = wire.Reader;
const Writer = wire.Writer;
const Error = wire.Error;

const piece_types = [_][]const u8{
    "unsupported",       "persona_skeleton",  "persona_body",      "persona_skin",           "persona_bottom",       "persona_feet",
    "persona_dress",     "persona_top",       "persona_high_pants", "persona_hands",          "persona_outerwear",    "persona_facial_hair",
    "persona_mouth",     "persona_eyes",      "persona_hair",      "persona_hood",           "persona_back",         "persona_face_accessory",
    "persona_head",      "persona_legs",      "persona_left_leg",  "persona_right_leg",      "persona_arms",         "persona_left_arm",
    "persona_right_arm", "persona_capes",     "persona_classic_skin", "persona_emote",       "unsupported",
};

/// Tint names the native protocol shortened, next to the name 1.16.100 uses.
const tint_names = [_][2][]const u8{
    .{ "hands", "persona_hand" },
    .{ "facialhair", "persona_facial_hair" },
    .{ "faceaccessory", "persona_face_accessory" },
    .{ "leftleg", "persona_left_leg" },
    .{ "rightleg", "persona_right_leg" },
    .{ "leftarm", "persona_left_arm" },
    .{ "rightarm", "persona_right_arm" },
    .{ "classicskin", "persona_classic_skin" },
};

pub fn uuidText(w: *Writer, raw: *const [16]u8) Error!void {
    const hex = "0123456789abcdef";
    var text: [36]u8 = undefined;
    var at: usize = 0;
    for (0..16) |i| {
        // Each half travels byte-reversed
        const byte = if (i < 8) raw[7 - i] else raw[23 - i];
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            text[at] = '-';
            at += 1;
        }
        text[at] = hex[byte >> 4];
        text[at + 1] = hex[byte & 15];
        at += 2;
    }
    try w.str(&text);
}

fn hexByte(out: []u8, byte: u8) void {
    const hex = "0123456789abcdef";
    out[0] = hex[byte >> 4];
    out[1] = hex[byte & 15];
}

pub const Skin = struct {
    /// ID, resource patch, size and image, unchanged
    head: []const u8,
    animations: []const u8,
    animation_count: u32,
    /// Cape size, cape image and geometry, unchanged
    cape: []const u8,
    animation_data: []const u8,
    /// Cape ID and full ID, unchanged
    ids: []const u8,
    arm_size: u8,
    colour: [4]u8,
    pieces: []const u8,
    piece_count: u32,
    tints: []const u8,
    tint_count: u32,
    flags: [3]u8,
    trusted: bool,
    empty: bool,

    pub fn read(r: *Reader) Error!Skin {
        var skin: Skin = undefined;
        var start = r.pos;
        const id = try r.str();
        _ = try r.str();
        try r.skip(8);
        const image = try r.str();
        skin.head = r.since(start);

        skin.animation_count = try r.count(21);
        start = r.pos;
        for (0..skin.animation_count) |_| {
            try r.skip(8);
            _ = try r.str();
            _ = try r.vu32();
            try r.skip(4);
            _ = try r.vu32();
        }
        skin.animations = r.since(start);

        start = r.pos;
        try r.skip(8);
        const cape = try r.str();
        const geometry = try r.str();
        skin.cape = r.since(start);
        _ = try r.str();
        start = r.pos;
        _ = try r.str();
        skin.animation_data = r.since(start);
        start = r.pos;
        _ = try r.str();
        _ = try r.str();
        skin.ids = r.since(start);
        skin.arm_size = try r.byte();
        skin.colour = (try r.take(4))[0..4].*;

        skin.piece_count = try r.count(23);
        start = r.pos;
        for (0..skin.piece_count) |_| {
            _ = try r.str();
            try r.skip(20);
            try r.skip(1);
            _ = try r.str();
        }
        skin.pieces = r.since(start);

        skin.tint_count = try r.count(17);
        start = r.pos;
        for (0..skin.tint_count) |_| {
            _ = try r.str();
            try r.skip(16);
        }
        skin.tints = r.since(start);

        skin.flags = (try r.take(3))[0..3].*;
        try r.skip(2);
        skin.trusted = std.mem.eql(u8, try r.str(), "True");
        _ = try r.str();
        skin.empty = id.len == 0 and image.len == 0 and cape.len == 0 and geometry.len == 0 and skin.piece_count == 0 and skin.tint_count == 0;
        return skin;
    }

    /// Everything but the trusted flag, which 1.16.100 sends apart.
    pub fn write(skin: *const Skin, w: *Writer) Error!void {
        try w.raw(skin.head);
        try w.int(u32, skin.animation_count);
        var r: Reader = .init(skin.animations);
        for (0..skin.animation_count) |_| {
            try w.raw(try r.take(8));
            try w.str(try r.str());
            try w.int(u32, try r.vu32());
            try w.raw(try r.take(4));
            try w.int(u32, try r.vu32());
        }
        try w.raw(skin.cape);
        try w.raw(skin.animation_data);
        try w.raw(&skin.flags);
        try w.raw(skin.ids);
        if (skin.empty) {
            try w.str("");
            try w.str("");
        } else {
            try w.str(if (skin.arm_size == 0) "slim" else "wide");
            // Colours travel as blue, green, red, alpha
            var text: [7]u8 = undefined;
            text[0] = '#';
            hexByte(text[1..3], skin.colour[2]);
            hexByte(text[3..5], skin.colour[1]);
            hexByte(text[5..7], skin.colour[0]);
            try w.str(&text);
        }
        try w.int(u32, skin.piece_count);
        r = .init(skin.pieces);
        for (0..skin.piece_count) |_| {
            try w.str(try r.str());
            const kind = try r.int(u32);
            try w.str(if (kind < piece_types.len) piece_types[kind] else "unsupported");
            try uuidText(w, (try r.take(16))[0..16]);
            try w.byte(try r.byte());
            try w.str(try r.str());
        }
        try w.int(u32, skin.tint_count);
        r = .init(skin.tints);
        for (0..skin.tint_count) |_| {
            try tintName(w, try r.str());
            try w.int(u32, 4);
            for (0..4) |_| {
                const c = try r.take(4);
                var text: [9]u8 = undefined;
                text[0] = '#';
                hexByte(text[1..3], c[3]);
                hexByte(text[3..5], c[2]);
                hexByte(text[5..7], c[1]);
                hexByte(text[7..9], c[0]);
                try w.str(&text);
            }
        }
    }

    /// An upper bound on what `write` produces for a skin read from `native` bytes.
    pub fn slack(skin: *const Skin) usize {
        return 64 + @as(usize, skin.animation_count) * 8 + @as(usize, skin.piece_count) * 64 + @as(usize, skin.tint_count) * 64;
    }
};

fn tintName(w: *Writer, native: []const u8) Error!void {
    for (tint_names) |pair| {
        if (std.mem.eql(u8, native, pair[0])) return w.str(pair[1]);
    }
    if (native.len == 0 or std.mem.eql(u8, native, "unsupported")) return w.str(native);
    const prefix = "persona_";
    try w.vu32(@intCast(prefix.len + native.len));
    try w.raw(prefix);
    try w.raw(native);
}

fn nibble(c: u8) Error!u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => error.Malformed,
    };
}

/// A UUID in the text forms 1.16.100 may send, as the native 16 bytes.
fn uuidBytes(w: *Writer, text: []const u8) Error!void {
    var digits = text;
    if (digits.len == 45 and std.ascii.eqlIgnoreCase(digits[0..9], "urn:uuid:")) digits = digits[9..];
    if (digits.len == 38 and digits[0] == '{' and digits[37] == '}') digits = digits[1..37];
    const dashed = digits.len == 36;
    if (!dashed and digits.len != 32) return error.Malformed;
    var value: [16]u8 = undefined;
    var at: usize = 0;
    for (&value, 0..) |*byte, i| {
        if (dashed and (i == 4 or i == 6 or i == 8 or i == 10)) {
            if (digits[at] != '-') return error.Malformed;
            at += 1;
        }
        byte.* = try nibble(digits[at]) << 4 | try nibble(digits[at + 1]);
        at += 2;
    }
    const out = try w.room(16);
    for (0..16) |i| out[i] = if (i < 8) value[7 - i] else value[23 - i];
}

/// A colour 1.16.100 writes as "#rrggbb" or "#aarrggbb", as the native four
/// bytes. No colour at all is transparent black.
fn colourBytes(w: *Writer, text: []const u8) Error!void {
    const hex = if (text.len > 0 and text[0] == '#') text[1..] else text;
    var argb: [4]u8 = .{ 0xff, 0, 0, 0 };
    if (hex.len == 0 or (hex.len == 1 and hex[0] == '0')) {
        argb[0] = 0;
    } else if (hex.len == 6 or hex.len == 8) {
        const skip = 4 - hex.len / 2;
        for (argb[skip..], 0..) |*byte, i| byte.* = try nibble(hex[i * 2]) << 4 | try nibble(hex[i * 2 + 1]);
    } else return error.Malformed;
    try w.raw(&.{ argb[3], argb[2], argb[1], argb[0] });
}

fn tintNameUp(w: *Writer, old: []const u8) Error!void {
    for (tint_names) |pair| {
        if (std.mem.eql(u8, old, pair[1])) return w.str(pair[0]);
    }
    const prefix = "persona_";
    try w.str(if (std.mem.startsWith(u8, old, prefix)) old[prefix.len..] else old);
}

/// A 1.16.100 skin and the trusted flag that follows it, in the native layout.
/// `between` is how many strings sit between the skin and that flag.
pub fn up(p: wire.Pipe, comptime between: usize) Error!void {
    const r = p.r;
    const w = p.w;
    _ = try p.str();
    _ = try p.str();
    _ = try p.bytes(8);
    _ = try p.str();
    const animations = try r.int(u32);
    if (animations > r.remaining() / 24) return error.Malformed;
    try w.vu32(animations);
    for (0..animations) |_| {
        _ = try p.bytes(8);
        _ = try p.str();
        try w.vu32(try r.int(u32));
        _ = try p.bytes(4);
        try w.vu32(try r.int(u32));
    }
    _ = try p.bytes(8);
    _ = try p.str();
    _ = try p.str();
    // The version of the engine the geometry was made for, which 1.16.100 leaves out
    try w.str("");
    _ = try p.str();
    const flags = (try r.take(3))[0..3].*;
    _ = try p.str();
    _ = try p.str();
    try w.byte(if (std.ascii.eqlIgnoreCase(try r.str(), "slim")) 0 else 1);
    try colourBytes(w, try r.str());

    const pieces = try r.int(u32);
    if (pieces > r.remaining() / 5) return error.Malformed;
    try w.vu32(pieces);
    for (0..pieces) |_| {
        _ = try p.str();
        const kind = try r.str();
        const number: u32 = for (piece_types, 0..) |name, i| {
            if (std.mem.eql(u8, kind, name)) break @intCast(i);
        } else 0;
        try w.int(u32, number);
        try uuidBytes(w, try r.str());
        _ = try p.byte();
        _ = try p.str();
    }

    const tints = try r.int(u32);
    if (tints > r.remaining() / 9) return error.Malformed;
    try w.vu32(tints);
    for (0..tints) |_| {
        try tintNameUp(w, try r.str());
        if (try r.int(u32) != 4) return error.Malformed;
        for (0..4) |_| try colourBytes(w, try r.str());
    }

    var after = r.*;
    for (0..between) |_| _ = try after.str();
    const trusted = try after.boolean();
    try w.raw(&flags);
    try w.boolean(false);
    try w.boolean(true);
    try w.str(if (trusted) "True" else "False");
    try w.str("");
}
