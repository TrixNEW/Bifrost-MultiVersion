//! The plugin's settings file: `key = value` lines, `#` for comments.
const std = @import("std");
const translate = @import("translate.zig");

pub const path = "plugins/MultiVersion.toml";

pub const Config = struct {
    /// Protocols clients may join with besides the native one
    protocols: Protocols = .{ .v419 = true },
    /// What happens to a session whose backend sends something that cannot
    /// be turned into the client's protocol
    on_untranslatable: translate.Policy = .drop,
    /// Pass block entities on with the items they hold, which 1.16.100 may
    /// not know
    raw_block_entities: bool = false,
    /// The stock block that stands in for blocks the backend added itself
    custom_block: Name = .of("minecraft:air"),
    /// Sessions of older protocols allowed at once; 0 for no limit of its own
    max_sessions: u32 = 0,
    /// Log packets that could not be translated, by number only
    log_failures: bool = true,
};

/// A block name, kept by value as the file's text does not stay.
pub const Name = struct {
    bytes: [64]u8 = @splat(0),
    len: u8 = 0,

    pub fn of(text: []const u8) Name {
        var name: Name = .{ .len = @intCast(text.len) };
        @memcpy(name.bytes[0..text.len], text);
        return name;
    }

    pub fn slice(self: *const Name) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub const Protocols = struct { v419: bool = false };

pub const Error = error{ Syntax, UnknownKey, BadValue, UnknownProtocol };

/// Where parsing stopped, for the message.
pub const Failure = struct { line: u32 = 0 };

pub fn parse(text: []const u8, failure: *Failure) Error!Config {
    var config: Config = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |whole| {
        failure.line += 1;
        const line = std.mem.trim(u8, whole[0 .. std.mem.indexOfScalar(u8, whole, '#') orelse whole.len], " \t\r");
        if (line.len == 0) continue;
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.Syntax;
        const key = std.mem.trim(u8, line[0..equals], " \t");
        const value = std.mem.trim(u8, line[equals + 1 ..], " \t");
        if (std.mem.eql(u8, key, "protocols")) {
            if (value.len < 2 or value[0] != '[' or value[value.len - 1] != ']') return error.BadValue;
            config.protocols = .{};
            var numbers = std.mem.tokenizeAny(u8, value[1 .. value.len - 1], ", \t");
            while (numbers.next()) |number| {
                switch (std.fmt.parseInt(u32, number, 10) catch return error.BadValue) {
                    419 => config.protocols.v419 = true,
                    else => return error.UnknownProtocol,
                }
            }
        } else if (std.mem.eql(u8, key, "on_untranslatable")) {
            config.on_untranslatable = std.meta.stringToEnum(translate.Policy, try string(value)) orelse return error.BadValue;
        } else if (std.mem.eql(u8, key, "raw_block_entities")) {
            config.raw_block_entities = try boolean(value);
        } else if (std.mem.eql(u8, key, "custom_block")) {
            const name = try string(value);
            if (name.len > 64) return error.BadValue;
            config.custom_block = .of(name);
        } else if (std.mem.eql(u8, key, "log_failures")) {
            config.log_failures = try boolean(value);
        } else if (std.mem.eql(u8, key, "max_sessions")) {
            config.max_sessions = std.fmt.parseInt(u32, value, 10) catch return error.BadValue;
        } else return error.UnknownKey;
    }
    return config;
}

fn string(value: []const u8) Error![]const u8 {
    if (value.len < 2 or value[0] != '"' or value[value.len - 1] != '"') return error.BadValue;
    return value[1 .. value.len - 1];
}

fn boolean(value: []const u8) Error!bool {
    if (std.mem.eql(u8, value, "true")) return true;
    if (std.mem.eql(u8, value, "false")) return false;
    return error.BadValue;
}

test "settings are read, and a mistake names its line" {
    var failure: Failure = .{};
    const config = try parse(
        \\# comment
        \\protocols = [ 419 ]
        \\on_untranslatable = "disconnect"  # why
        \\raw_block_entities = true
        \\max_sessions = 40
        \\custom_block = "minecraft:stone"
        \\log_failures = false
    , &failure);
    try std.testing.expect(config.protocols.v419 and config.raw_block_entities and !config.log_failures);
    try std.testing.expectEqual(translate.Policy.disconnect, config.on_untranslatable);
    try std.testing.expectEqual(@as(u32, 40), config.max_sessions);
    try std.testing.expectEqualStrings("minecraft:stone", config.custom_block.slice());

    failure = .{};
    try std.testing.expect(!(try parse("protocols = []", &failure)).protocols.v419);
    try std.testing.expectEqual(Config{}, try parse("", &failure));
    const bad = [_]struct { []const u8, Error }{
        .{ "\nprotocols = [486]", error.UnknownProtocol },
        .{ "\nnonsense", error.Syntax },
        .{ "\ncolour = 1", error.UnknownKey },
        .{ "\nmax_sessions = many", error.BadValue },
        .{ "\non_untranslatable = drop", error.BadValue },
        .{ "\nraw_block_entities = yes", error.BadValue },
    };
    for (bad) |case| {
        failure = .{};
        try std.testing.expectError(case[1], parse(case[0], &failure));
        try std.testing.expectEqual(@as(u32, 2), failure.line);
    }
}
