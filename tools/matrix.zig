//! Writes the compatibility matrix: one entry per packet and direction, from
//! the rule tables the plugin runs on. A packet of the native protocol with
//! no rule fails the run, so an update cannot leave one out unnoticed.
const std = @import("std");
const mv = @import("multiversion");
const v419 = mv.v419;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buffer: [4096]u8 = undefined;
    const file = try std.Io.Dir.cwd().createFile(io, args[1], .{});
    defer file.close(io);
    var out = file.writer(io, &buffer);
    const w = &out.interface;

    try w.print("{{\n  \"native\": {{ \"protocol\": {d}, \"version\": \"{s}\" }},\n  \"old\": {{ \"protocol\": {d}, \"version\": \"{s}\" }},\n  \"packets\": [", .{
        mv.packets.native_protocol, mv.packets.native_version, v419.protocol, v419.minecraft_version,
    });
    var missing: u32 = 0;
    var first = true;
    for (mv.packets.native) |packet| {
        if (packet.clientbound and v419.rules.clientbound[packet.id] == null) {
            std.debug.print("no clientbound rule for {d} {s}\n", .{ packet.id, packet.name });
            missing += 1;
        }
    }
    inline for (.{ .{ "clientbound", &v419.rules.clientbound }, .{ "serverbound", &v419.rules.serverbound } }) |side| {
        for (side[1], 0..) |maybe, id| {
            const rule = maybe orelse continue;
            try w.print("{s}\n    {{ \"direction\": \"{s}\", \"id\": {d}, \"name\": \"{s}\", \"class\": \"{t}\", \"action\": \"{s}\"", .{
                if (first) "" else ",", side[0], id, rule.name, rule.class,
                switch (rule.action) {
                    .pass => "pass",
                    .drop => "drop",
                    .rewrite, .custom => "translate",
                },
            });
            first = false;
            switch (rule.action) {
                .rewrite => |rewrite| if (rewrite.id) |to| try w.print(", \"becomes\": {d}", .{to}),
                else => {},
            }
            if (rule.note.len != 0) try w.print(", \"note\": {f}", .{std.json.fmt(rule.note, .{})});
            if (rule.deviates.len != 0) try w.print(", \"differs_from_go_multiversion\": {f}", .{std.json.fmt(rule.deviates, .{})});
            try w.writeAll(" }");
        }
    }
    try w.writeAll("\n  ]\n}\n");
    try w.flush();
    if (missing != 0) return error.PacketWithoutRule;
}
