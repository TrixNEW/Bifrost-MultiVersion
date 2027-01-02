//! A simulated 1.16.100 client plays through the real proxy with the real
//! plugin file loaded from disk: RakNet, login by certificate chain, CFB8,
//! packs, spawning, chat, blocks, a chunk, and a change of server. This is
//! not Minecraft: it checks that the pieces work together, while what a real
//! client makes of them has to be seen in one.
const std = @import("std");
const bedwire = @import("bedwire");
const bifrost = @import("bifrost");
const wire = @import("multiversion/wire.zig");
const tables = @import("multiversion/tables.zig");
const options = @import("multiversion/options.zig");
const managed = @import("../support/managed.zig");
const Rig = @import("../support/rig.zig").Rig;

const control = bedwire.control;
const Ecdsa = managed.Ecdsa;
const io = std.testing.io;
const gpa = std.testing.allocator;

const protocol = 419;

/// What 1.16.100 calls the packets this test sends and reads.
const Id = struct {
    const text = 9;
    const start_game = 11;
    const update_block = 21;
    const play_status = 2;
    const player_action = 36;
    const command_request = 77;
    const level_chunk = 58;
    const change_dimension = 61;
    const request_chunk_radius = 69;
    const biome_definition_list = 122;
    const item_component = 162;
};

const Client = struct {
    player: *managed.Player,
    packets: std.ArrayList([]u8) = .empty,
    /// Packets with a number 1.16.100 does not know, which a real one may
    /// not survive
    newer: u32 = 0,

    const features: bedwire.SessionFeatures = .{
        .uses_request_network_settings = false,
        .compression_mode = .implicit,
        .initial_algorithm = .deflate,
        .supports_snappy = false,
        .login_flow = .certificate_chain,
        .resource_pack_flow = .classic,
        .resource_pack_response = .fixed,
        .cipher = .cfb8,
    };

    fn join(self: *Client, rig: *Rig) !void {
        const keys: [3]Ecdsa.KeyPair = .{ try managed.proxyKey(40), try managed.proxyKey(41), try managed.proxyKey(42) };
        rig.running.proxy.managed.?.chain_root = keys[1].public_key;
        const player = try managed.Player.connectOver(.raknet, io, rig.running.raknetAddress(), 40, managed.limits);
        self.* = .{ .player = player };
        errdefer self.leave();
        player.session.deinit();
        player.session = try .init(.client, .{
            .pool = player.pool,
            .policy = .{ .encryption = .required, .connection_request_format = .legacy_chain },
            .features = features,
            .protocol_version = protocol,
        });
        {
            const request = try loginRequest(keys, "Alex", "2535400000000040");
            defer gpa.free(request);
            const storage = try gpa.alloc(u8, request.len + 32);
            defer gpa.free(storage);
            try player.send(&.{try bedwire.auth.login.encodeLoginPacket(protocol, storage, request, managed.limits)});
        }
        try player.encrypt(keys[0]);
        try player.awaitLoginStatus();

        var buffer: [64]u8 = undefined;
        try player.send(&.{try control.encode(&buffer, control.FixedResourcePackClientResponse{ .status = .resource_pack_stack_finished })});
        try player.session.advance(.waiting_for_start_game);
        const start = try self.wait(Id.start_game);
        var r: wire.Reader = .init(start);
        _ = try r.header();
        _ = try r.vi64();
        player.runtime_id = try r.vu64();
        try player.session.advance(.spawn_ready);

        var w: wire.Writer = .init(&buffer);
        try w.vu32(Id.request_chunk_radius);
        try w.vi32(8);
        try player.send(&.{w.written()});
        _ = try self.wait(Id.play_status);
        try player.send(&.{try control.encode(&buffer, control.SetLocalPlayerAsInitialised{ .runtime_id = player.runtime_id })});
        try player.session.advance(.in_game);
    }

    fn leave(self: *Client) void {
        for (self.packets.items) |packet| gpa.free(packet);
        self.packets.deinit(gpa);
        self.player.destroy();
    }

    fn pump(self: *Client) !void {
        var batch = try self.player.receive();
        defer batch.deinit();
        while (batch.next()) |packet| {
            if (packet.id > Id.item_component) self.newer += 1;
            try self.packets.ensureUnusedCapacity(gpa, 1);
            self.packets.appendAssumeCapacity(try gpa.dupe(u8, packet.bytes));
        }
    }

    fn find(self: *const Client, id: u32) ?[]const u8 {
        for (self.packets.items) |packet| {
            var r: wire.Reader = .init(packet);
            if ((r.header() catch continue) & wire.id_mask == id) return packet;
        }
        return null;
    }

    fn wait(self: *Client, id: u32) ![]const u8 {
        for (0..200) |_| {
            if (self.find(id)) |packet| return packet;
            try self.pump();
        }
        return error.NeverArrived;
    }

    fn forget(self: *Client) void {
        for (self.packets.items) |packet| gpa.free(packet);
        self.packets.clearRetainingCapacity();
    }

    fn say(self: *Client, message: []const u8) !void {
        var buffer: [256]u8 = undefined;
        var w: wire.Writer = .init(&buffer);
        try w.vu32(Id.text);
        try w.byte(1);
        try w.boolean(false);
        try w.str("Alex");
        try w.str(message);
        try w.str("2535400000000040");
        try w.str("");
        try self.player.send(&.{w.written()});
    }

    fn expectHeard(self: *Client, message: []const u8) !void {
        var r: wire.Reader = .init(try self.wait(Id.text));
        _ = try r.header();
        try std.testing.expectEqual(@as(u8, 1), try r.byte());
        try std.testing.expect(!try r.boolean());
        try std.testing.expectEqualStrings("Alex", try r.str());
        try std.testing.expectEqualStrings(message, try r.str());
        try std.testing.expectEqualStrings("2535400000000040", try r.str());
        _ = try r.str();
        try std.testing.expect(r.done());
    }

    fn action(self: *Client, kind: i32) !void {
        var buffer: [64]u8 = undefined;
        var w: wire.Writer = .init(&buffer);
        try w.vu32(Id.player_action);
        try w.vu64(self.player.runtime_id);
        try w.vi32(kind);
        try w.vi32(0);
        try w.vu32(0);
        try w.vi32(0);
        try w.vi32(0);
        try self.player.send(&.{w.written()});
    }
};

fn keyHeader(allocator: std.mem.Allocator, key: Ecdsa.KeyPair) ![]u8 {
    return std.fmt.allocPrint(allocator, "{{\"alg\":\"ES384\",\"x5u\":\"{s}\"}}", .{bedwire.auth.login.encodedPublicKey(key.public_key)});
}

/// The login of a client from before Microsoft tokens: three links, the
/// second signed by what the proxy takes for Mojang's key.
fn loginRequest(keys: [3]Ecdsa.KeyPair, name: []const u8, xuid: []const u8) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const now = std.Io.Clock.real.now(io).toSeconds();
    var tokens: [3][]u8 = undefined;
    for (keys, &tokens, 0..) |key, *token, i| {
        const payload = try std.fmt.allocPrint(arena, "{{\"iss\":\"Mojang\",\"exp\":{d},\"certificateAuthority\":true,\"identityPublicKey\":\"{s}\"," ++
            "\"extraData\":{{\"displayName\":\"{s}\",\"identity\":\"b1b01c3d-6df3-3635-b286-9a2cfbcf76be\",\"XUID\":\"{s}\"}}}}", .{ now + 3600, bedwire.auth.login.encodedPublicKey(keys[(i + 1) % 3].public_key), name, xuid });
        token.* = try bedwire.auth.login.sign(arena, key, try keyHeader(arena, key), payload, .{});
    }
    const chain = try std.fmt.allocPrint(arena, "{{\"chain\":[\"{s}\",\"{s}\",\"{s}\"]}}", .{ tokens[0], tokens[1], tokens[2] });
    const client_data = try bedwire.auth.login.sign(arena, keys[0], try keyHeader(arena, keys[0]), "{\"SkinId\":\"old\",\"ServerAddress\":\"proxy\"}", .{});
    return bedwire.auth.encodeConnectionRequest(gpa, .{ .chain_data = chain, .client_data = client_data }, .{});
}

/// The plugin file, loaded the way the proxy loads what is in its folder.
const Loaded = struct {
    tmp: std.testing.TmpDir,
    plugins: bifrost.Plugins,

    fn init(self: *Loaded) !void {
        self.tmp = std.testing.tmpDir(.{ .iterate = true });
        errdefer self.tmp.cleanup();
        try std.Io.Dir.cwd().copyFile(options.plugin, self.tmp.dir, "MultiVersion" ++ bifrost.Plugins.Package.library_extension, io, .{});
        self.plugins = try .init(gpa, &.{}, .{});
        errdefer self.plugins.deinit();
        const root = try self.tmp.dir.realPathFileAlloc(io, ".", gpa);
        defer gpa.free(root);
        try bifrost.Plugins.Package.discover(&self.plugins, io, root, &.{});
        try std.testing.expectEqual(@as(usize, 1), self.plugins.loaded.items.len);
    }

    fn deinit(self: *Loaded) void {
        self.plugins.deinit();
        self.tmp.cleanup();
    }
};

test "a 1.16.100 client joins, plays and changes servers beside a native player" {
    var loaded: Loaded = undefined;
    try loaded.init();
    defer loaded.deinit();
    var versions: [7]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &.{10}, try loaded.plugins.raknetVersions(&versions));

    var rig: Rig = undefined;
    try rig.start(.{ .player_over = .raknet, .plugins = &loaded.plugins });
    defer rig.deinit();
    // A block for the client to see as soon as it joins
    var block_buffer: [32]u8 = undefined;
    var block: wire.Writer = .init(&block_buffer);
    try block.vu32(Id.update_block);
    for ([_]i32{ 4, 70, -9 }) |axis| try block.vi32(axis);
    // This server numbers blocks by hash, and says so in its StartGame
    try block.vu32(tables.blocks.hash(1));
    try block.vu32(3);
    try block.vu32(0);
    rig.a.join_packet = block.written();
    rig.b.join_packet = block.written();

    const before = rig.a.spawns.load(.acquire);
    var client: Client = undefined;
    try client.join(&rig);
    defer client.leave();
    try std.testing.expectEqual(1, rig.stats().adapted_sessions);

    // The server was given a login as complete as a current client's
    const client_data = rig.running.proxy.links.get(2).?.managed.?.client_data.?;
    for ([_][]const u8{ "\"SkinId\":\"old\"", "\"TrustedSkin\":false", "\"MemoryTier\":0" }) |field| try std.testing.expect(std.mem.indexOf(u8, client_data, field) != null);

    // The join the client saw is a 1.16.100 one
    const start = client.find(Id.start_game).?;
    try std.testing.expect(std.mem.indexOf(u8, start, "\x081.16.100") != null);
    try std.testing.expect(start.len > tables.items.start_game_table.len);
    try std.testing.expect((try client.wait(Id.biome_definition_list)).len > 1000);
    try std.testing.expectEqualSlices(u8, &.{ 0xa2, 0x01, 0x00 }, try client.wait(Id.item_component));
    var r: wire.Reader = .init(try client.wait(Id.update_block));
    _ = try r.header();
    try std.testing.expectEqual(@as(i32, 4), try r.vi32());
    try std.testing.expectEqual(@as(u32, 70), try r.vu32());
    try std.testing.expectEqual(@as(i32, -9), try r.vi32());
    try std.testing.expectEqual(@as(u32, tables.blocks.toOld(1).?), try r.vu32());

    // Chat goes out, is echoed by the server and comes back
    try client.say("hello from 1.16");
    try client.expectHeard("hello from 1.16");
    // The proxy spreads players over its servers
    const on_a = rig.a.spawns.load(.acquire) > before;
    const home, const away = if (on_a) .{ &rig.a, &rig.b } else .{ &rig.b, &rig.a };

    // The server reads what the client does as native packets, with the
    // proxy's own decoder
    const commands = home.commands.load(.acquire);
    var buffer: [256]u8 = undefined;
    var w: wire.Writer = .init(&buffer);
    try w.vu32(Id.command_request);
    try w.str("/spawn");
    try w.vu32(0);
    try w.raw(&(@as([16]u8, @splat(7))));
    try w.str("");
    try w.boolean(false);
    try client.player.send(&.{w.written()});
    client.forget();
    try client.say("after");
    try client.expectHeard("after");
    try std.testing.expectEqual(commands + 1, home.commands.load(.acquire));

    // To the other server: the dimension changes, and the client is heard there
    client.forget();
    const spawns = away.spawns.load(.acquire);
    try rig.running.proxy.requestTransfer(2, .of(@intFromBool(on_a)));
    var acknowledged: usize = 0;
    for (0..400) |_| {
        if (away.spawns.load(.acquire) > spawns) break;
        var changes: usize = 0;
        for (client.packets.items) |packet| {
            if (packet[0] == Id.change_dimension) changes += 1;
        }
        while (acknowledged < changes) : (acknowledged += 1) try client.action(14);
        client.player.timeout_ms = 20;
        client.pump() catch |err| if (err != error.NoMessage) return err;
    } else return error.NeverArrived;
    client.player.timeout_ms = 5_000;
    try std.testing.expect(acknowledged != 0);
    client.forget();
    try client.say("over here");
    try client.expectHeard("over here");
    try std.testing.expectEqual(1, rig.stats().transfers_committed);

    try std.testing.expectEqual(0, rig.stats().adapter_failures);
    try std.testing.expectEqual(@as(u32, 0), client.newer);
    // The native player never noticed
    try rig.player.echo("native");
}

test "a 1.16.100 client that sends nonsense is removed alone" {
    var loaded: Loaded = undefined;
    try loaded.init();
    defer loaded.deinit();
    var rig: Rig = undefined;
    try rig.start(.{ .player_over = .raknet, .plugins = &loaded.plugins });
    defer rig.deinit();
    var client: Client = undefined;
    try client.join(&rig);
    defer client.leave();
    // A chat message that ends in the middle
    try client.player.send(&.{&.{ Id.text, 1, 0, 200 }});
    try rig.waitFor(.adapter_failures, 1);
    try rig.player.echo("native");
}
