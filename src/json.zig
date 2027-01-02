//! Just enough JSON to rearrange a document without building it in memory:
//! values are found and copied as the bytes they were sent as.
const std = @import("std");

pub const Error = error{Invalid};

/// Nesting deeper than any form goes. A deeper document is not rearranged.
const max_depth = 32;

pub const Kind = enum { object, array, string, other };

pub fn kind(value: []const u8) Kind {
    return switch (value[0]) {
        '{' => .object,
        '[' => .array,
        '"' => .string,
        else => .other,
    };
}

fn skipSpace(text: []const u8, at: usize) usize {
    var i = at;
    while (i < text.len and (text[i] == ' ' or text[i] == '\t' or text[i] == '\n' or text[i] == '\r')) i += 1;
    return i;
}

fn stringEnd(text: []const u8, at: usize) Error!usize {
    var i = at + 1;
    while (i < text.len) : (i += 1) {
        switch (text[i]) {
            '"' => return i + 1,
            '\\' => i += 1,
            0...0x1f => return error.Invalid,
            else => {},
        }
    }
    return error.Invalid;
}

/// Where the value starting at `at` ends.
fn valueEnd(text: []const u8, at: usize, depth: u32) Error!usize {
    if (at >= text.len or depth > max_depth) return error.Invalid;
    switch (text[at]) {
        '"' => return stringEnd(text, at),
        '{', '[' => {
            const object = text[at] == '{';
            const close: u8 = if (object) '}' else ']';
            var i = skipSpace(text, at + 1);
            if (i < text.len and text[i] == close) return i + 1;
            while (true) {
                if (object) {
                    if (i >= text.len or text[i] != '"') return error.Invalid;
                    i = skipSpace(text, try stringEnd(text, i));
                    if (i >= text.len or text[i] != ':') return error.Invalid;
                    i = skipSpace(text, i + 1);
                }
                i = skipSpace(text, try valueEnd(text, i, depth + 1));
                if (i >= text.len) return error.Invalid;
                if (text[i] == close) return i + 1;
                if (text[i] != ',') return error.Invalid;
                i = skipSpace(text, i + 1);
            }
        },
        else => {
            var i = at;
            while (i < text.len) : (i += 1) switch (text[i]) {
                '0'...'9', '-', '+', '.', 'a'...'z', 'A'...'Z' => {},
                else => break,
            };
            if (i == at) return error.Invalid;
            return i;
        },
    }
}

/// The one value a document holds, without the space around it.
pub fn document(text: []const u8) Error![]const u8 {
    const start = skipSpace(text, 0);
    const end = try valueEnd(text, start, 0);
    if (skipSpace(text, end) != text.len) return error.Invalid;
    return text[start..end];
}

pub const Member = struct {
    /// The key between its quotes, still escaped
    key: []const u8,
    value: []const u8,
};

/// Walks the members of an object or the elements of an array that
/// `document` has already accepted.
pub const Walker = struct {
    text: []const u8,
    at: usize,
    object: bool,

    pub fn init(value: []const u8) Walker {
        return .{ .text = value, .at = skipSpace(value, 1), .object = value[0] == '{' };
    }

    pub fn next(self: *Walker) ?Member {
        const text = self.text;
        if (text[self.at] == '}' or text[self.at] == ']') return null;
        var key: []const u8 = "";
        if (self.object) {
            const end = stringEnd(text, self.at) catch unreachable;
            key = text[self.at + 1 .. end - 1];
            self.at = skipSpace(text, skipSpace(text, end) + 1);
        }
        const end = valueEnd(text, self.at, 0) catch unreachable;
        const value = text[self.at..end];
        self.at = skipSpace(text, end);
        if (text[self.at] == ',') self.at = skipSpace(text, self.at + 1);
        return .{ .key = key, .value = value };
    }
};

/// The last member of an object with this key, as a later one replaces an
/// earlier one.
pub fn find(object: []const u8, key: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    var walk: Walker = .init(object);
    while (walk.next()) |member| {
        if (is(member.key, key)) found = member.value;
    }
    return found;
}

/// What is between a string's quotes.
pub fn inner(string: []const u8) []const u8 {
    return string[1 .. string.len - 1];
}

/// Whether an escaped string spells this plain ASCII word.
pub fn is(escaped: []const u8, word: []const u8) bool {
    if (std.mem.indexOfScalar(u8, escaped, '\\') == null) return std.mem.eql(u8, escaped, word);
    var i: usize = 0;
    for (word) |want| {
        if (i >= escaped.len) return false;
        var have = escaped[i];
        i += 1;
        if (have == '\\') {
            if (i >= escaped.len) return false;
            have = escaped[i];
            i += 1;
            if (have == 'u') {
                if (i + 4 > escaped.len) return false;
                have = std.math.cast(u8, std.fmt.parseInt(u16, escaped[i..][0..4], 16) catch return false) orelse return false;
                i += 4;
            } else if (have != '"' and have != '\\' and have != '/') return false;
        }
        if (have != want) return false;
    }
    return i == escaped.len;
}

test "values are found and walked as sent" {
    const text = " {\"a\" : [1, {\"b\":\"x\\\"y\"} ,true], \"t\\u0079pe\":\"form\", \"a\": null } ";
    const doc = try document(text);
    try std.testing.expectEqualStrings("null", find(doc, "a").?);
    try std.testing.expect(is(inner(find(doc, "type").?), "form"));
    try std.testing.expect(find(doc, "b") == null);
    var walk: Walker = .init("[1, {\"b\":\"x\\\"y\"} ,true]");
    try std.testing.expectEqualStrings("1", walk.next().?.value);
    try std.testing.expectEqualStrings("{\"b\":\"x\\\"y\"}", walk.next().?.value);
    try std.testing.expectEqualStrings("true", walk.next().?.value);
    try std.testing.expect(walk.next() == null);
    for ([_][]const u8{ "", "{", "{\"a\"}", "[1,]", "{\"a\":1,}", "\"x", "[1] 2", "{a:1}" }) |bad| try std.testing.expectError(error.Invalid, document(bad));
    var deep: [80]u8 = @splat('[');
    @memset(deep[40..], ']');
    try std.testing.expectError(error.Invalid, document(&deep));
    try std.testing.expectEqualStrings("[[[]]]", try document(deep[37..43]));
}
