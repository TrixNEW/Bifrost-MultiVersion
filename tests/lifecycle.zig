//! Drives the plugin through its C entry point the way Bifrost does: load,
//! register, sessions opening and closing on several workers, every fixture
//! through the adapter's callbacks, the counters command, unload.
const std = @import("std");
const bifrost = @import("bifrost_plugin");
const mv = @import("multiversion");
const plugin = @import("plugin");
const options = @import("options");
const support = @import("support.zig");
const abi = bifrost.abi;

const FakeHost = struct {
    adapter: ?abi.ProtocolAdapter = null,
    command: ?abi.CommandFn = null,
    command_permission: abi.CommandPermission = .any,
    message: [512]u8 = undefined,
    message_len: usize = 0,
    warnings: u32 = 0,
    authenticated: ?abi.EventFn = null,
    protocol: u32 = 419,
    client_data: [1024]u8 = undefined,
    client_data_len: usize = 0,

    fn of(context: *anyopaque) *FakeHost {
        return @ptrCast(@alignCast(context));
    }

    fn log(context: *anyopaque, level: abi.LogLevel, _: abi.Str) callconv(.c) void {
        if (level == .warn or level == .err) of(context).warnings += 1;
    }

    fn workerCount(_: *anyopaque) callconv(.c) u32 {
        return 2;
    }

    fn registerCommandInfo(context: *anyopaque, info: ?*const abi.CommandInfo) callconv(.c) abi.Status {
        of(context).command = info.?.callback;
        of(context).command_permission = info.?.permission;
        return .ok;
    }

    fn registerProtocol(context: *anyopaque, adapter: ?*const abi.ProtocolAdapter) callconv(.c) abi.Status {
        if (of(context).adapter != null) return .invalid_argument;
        of(context).adapter = adapter.?.*;
        return .ok;
    }

    fn sendMessage(context: *anyopaque, _: abi.Player, text: abi.Str) callconv(.c) abi.Status {
        const self = of(context);
        self.message_len = @min(text.len, self.message.len);
        @memcpy(self.message[0..self.message_len], text.slice()[0..self.message_len]);
        return .ok;
    }

    fn subscribe(context: *anyopaque, kind: abi.EventKind, callback: ?abi.EventFn, _: ?*anyopaque) callconv(.c) abi.Status {
        if (kind != .player_authenticated) return .invalid_argument;
        of(context).authenticated = callback;
        return .ok;
    }

    fn playerProtocol(context: *anyopaque, _: abi.Player, out: ?*u32) callconv(.c) abi.Status {
        out.?.* = of(context).protocol;
        return .ok;
    }

    fn clientData(context: *anyopaque, _: abi.Player, out: ?*abi.Str) callconv(.c) abi.Status {
        const self = of(context);
        out.?.* = .of(self.client_data[0..self.client_data_len]);
        return .ok;
    }

    fn setClientData(context: *anyopaque, _: abi.Player, json: abi.Str) callconv(.c) abi.Status {
        const self = of(context);
        self.client_data_len = json.len;
        @memcpy(self.client_data[0..json.len], json.slice());
        return .ok;
    }

    /// A host with only what the plugin is known to call: anything else
    /// would crash the test, which is the point.
    fn table(self: *FakeHost) abi.Host {
        var host: abi.Host = undefined;
        host.struct_size = @sizeOf(abi.Host);
        host.abi_version = abi.version;
        host.context = self;
        host.log = log;
        host.worker_count = workerCount;
        host.register_command_info = registerCommandInfo;
        host.register_protocol = registerProtocol;
        host.send_message = sendMessage;
        host.subscribe = subscribe;
        host.player_protocol = playerProtocol;
        host.client_data = clientData;
        host.set_client_data = setClientData;
        host.revision = abi.api_revision;
        return host;
    }
};

test "the plugin loads, serves sessions on every worker and unloads" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var fake: FakeHost = .{};
    const host = fake.table();
    var loaded: abi.Plugin = .{};
    try std.testing.expectEqual(abi.Status.ok, bifrost.entry(plugin)(&host, &loaded));
    try std.testing.expect(loaded.capabilities.protocols);

    const adapter = fake.adapter.?;
    try std.testing.expectEqual(@as(u32, 419), adapter.protocol);
    try std.testing.expectEqual(@as(u32, 10), adapter.raknet_version);
    try std.testing.expect(adapter.flags.login_first and adapter.flags.legacy_chain and adapter.flags.cfb8 and adapter.flags.fixed_pack_response);
    try std.testing.expectEqual(abi.CommandPermission.admin, fake.command_permission);

    // A session of a protocol the adapter was not registered for is refused
    var none: ?*anyopaque = null;
    try std.testing.expect(adapter.open.?(adapter.user, &.{ .protocol = 486, .worker = 0 }, &none) != .ok);
    try std.testing.expect(none == null);

    var states: [6]?*anyopaque = @splat(null);
    for (&states, 0..) |*state, index| {
        try std.testing.expectEqual(abi.Status.ok, adapter.open.?(adapter.user, &.{ .protocol = 419, .worker = @intCast(index % 2) }, state));
        try std.testing.expect(state.* != null);
    }

    var sink: support.Sink = try .init(allocator, 8 << 20);
    defer sink.deinit();
    const abi_sink = sink.abiSink();
    var dir = try std.Io.Dir.cwd().openDir(io, options.fixtures, .{});
    defer dir.close(io);
    var packets: usize = 0;
    inline for (.{ .{ "clientbound.bin", abi.Direction.from_backend }, .{ "serverbound.bin", abi.Direction.from_player } }) |side| {
        const data = try dir.readFileAlloc(io, side[0], allocator, .unlimited);
        defer allocator.free(data);
        var fixture: support.Fixture = .{ .data = data };
        while (fixture.next()) |record| : (packets += 1) {
            sink.reset();
            const index = packets % states.len;
            const result = adapter.translate.?(adapter.user, &.{
                .direction = side[1],
                .worker = @intCast(index % 2),
                .id = record.id,
                .player = .{ .id = index + 1 },
                .state = states[index],
                .bytes = .of(record.input),
                .sink = &abi_sink,
            });
            try std.testing.expect(result == .pass or result == .handled or result == .fail);
            // Nothing is sent on for a packet that ends the session
            if (result != .handled) try std.testing.expectEqual(@as(usize, 0), sink.packets.items.len);
        }
    }
    try std.testing.expect(packets > 2000);

    // Only an older client's login is completed
    for ([_]u32{ 2259, 419 }) |protocol| {
        fake.protocol = protocol;
        fake.client_data_len = 2;
        @memcpy(fake.client_data[0..2], "{}");
        fake.authenticated.?(null, &.{ .kind = .player_authenticated, .player = .{ .id = 1 } }, null);
        try std.testing.expectEqual(protocol == 419, std.mem.indexOf(u8, fake.client_data[0..fake.client_data_len], "\"TrustedSkin\":false") != null);
    }

    for (states) |state| adapter.close.?(adapter.user, state);
    fake.command.?(null, &.{ .worker = 0, .player = .{ .id = 1 }, .name = .of("multiversion"), .args = .{} });
    const report = fake.message[0..fake.message_len];
    try std.testing.expect(std.mem.startsWith(u8, report, "MultiVersion: 0 sessions open, 6 opened, 6 closed."));
    loaded.shutdown.?(loaded.state);

    fake.adapter = null;
    try std.testing.expectEqual(abi.Status.ok, bifrost.entry(plugin)(&host, &loaded));
    defer loaded.shutdown.?(loaded.state);
    fake.command.?(null, &.{ .worker = 1, .player = .{ .id = 1 }, .name = .of("multiversion"), .args = .{} });
    try std.testing.expect(std.mem.startsWith(u8, fake.message[0..fake.message_len], "MultiVersion: 0 sessions open, 0 opened, 0 closed."));
}

test "the sample settings file holds the defaults" {
    const text = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, options.sample_config, std.testing.allocator, .limited(1 << 16));
    defer std.testing.allocator.free(text);
    var failure: mv.config.Failure = .{};
    try std.testing.expectEqual(mv.config.Config{}, try mv.config.parse(text, &failure));
}
