//! What players of another version cost the whole proxy. Runs inside Bifrost's
//! own benchmark, see run.sh. Players connect over RakNet with encryption, as
//! 1.16.100 and newer clients without NetherNet do, and say something that the
//! backend echoes, 20 times a second each: the rate of input packets.
const std = @import("std");
const bedwire = @import("bedwire");
const protocol = @import("bedrock_protocol");
const bifrost = @import("bifrost");
const sample = @import("sample");
const net = @import("net");
const harness = @import("harness.zig");
const managed = @import("managed.zig");

const control = bedwire.control;
const Ecdsa = bedwire.crypto.spki.Ecdsa;
const nowNs = harness.nowNs;

const old_protocol = 419;
const marker = "sent:";
const message_len = 128;
const tick_ns = 50 * std.time.ns_per_ms;

pub const Setup = struct { name: []const u8, plugins: []const u8, old_share: f32 };
const setups = [_]Setup{
    .{ .name = "native players", .plugins = "versions", .old_share = 0 },
    .{ .name = "native players, plugin loaded", .plugins = "versions+plugin", .old_share = 0 },
    .{ .name = "1.16.100 players", .plugins = "versions+plugin", .old_share = 1 },
    .{ .name = "half and half", .plugins = "versions+plugin", .old_share = 0.5 },
};

/// Whether this Bifrost can take players of another version at all. One that
/// cannot is still measured with native players.
const adapts = @hasField(bedwire.SessionFeatures, "resource_pack_response");

/// Makes the proxy take this benchmark's key for Mojang's.
pub fn trust(shared: *bifrost.Managed.Shared) void {
    if (adapts) shared.chain_root = chainRoot().public_key;
}

fn chainRoot() Ecdsa.KeyPair {
    return Ecdsa.KeyPair.generateDeterministic(@splat(41)) catch unreachable;
}

/// Loads the plugin file named by BIFROST_BENCH_PLUGIN.
pub fn load(plugins: *bifrost.Plugins, io: std.Io, environ: *const std.process.Environ.Map) !void {
    const path = environ.get("BIFROST_BENCH_PLUGIN") orelse return error.NoPlugin;
    var dir = try std.Io.Dir.cwd().openDir(io, std.fs.path.dirname(path) orelse ".", .{});
    defer dir.close(io);
    try bifrost.Plugins.Package.load(plugins, io, dir, std.fs.path.basename(path));
}

const Peer = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    old: bool,
    connection: *net.Connection,
    pool: bedwire.BufferPool,
    session: bedwire.Session,
    scratch: [1024]u8 = undefined,
    packet: []u8 = &.{},
    stamp: []u8 = &.{},
    latencies: std.ArrayList(u64) = .empty,
    sent: u64 = 0,
    received: u64 = 0,
    record_from: u64 = 0,
    until: u64 = 0,
    failed: ?anyerror = null,

    fn join(gpa: std.mem.Allocator, io: std.Io, address: std.Io.net.IpAddress, seed: u16, old: bool) !*Peer {
        if (old and !adapts) return error.Unsupported;
        const self = try gpa.create(Peer);
        errdefer gpa.destroy(self);
        var bytes: [Ecdsa.KeyPair.seed_length]u8 = @splat(7);
        std.mem.writeInt(u16, bytes[0..2], seed, .big);
        const key = try Ecdsa.KeyPair.generateDeterministic(bytes);
        self.* = .{ .gpa = gpa, .io = io, .old = old, .connection = try net.dialRakNet(gpa, io, address, 5_000), .pool = undefined, .session = undefined };
        errdefer self.connection.destroy();
        self.pool = try .init(gpa, managed.limits, .conservative());
        errdefer self.pool.deinit();
        var policy = bifrost.Managed.sessionPolicy(.bedrock);
        if (old) {
            policy.directions = null;
            policy.connection_request_format = .legacy_chain;
        }
        self.session = try .init(.client, .{
            .pool = &self.pool,
            .policy = policy,
            .protocol_version = if (old) old_protocol else protocol.protocol_version,
            .features = if (adapts and old) .{
                .uses_request_network_settings = false,
                .compression_mode = .implicit,
                .initial_algorithm = .deflate,
                .supports_snappy = false,
                .login_flow = .certificate_chain,
                .resource_pack_flow = .classic,
                .resource_pack_response = .fixed,
                .cipher = .cfb8,
            } else .{},
        });
        errdefer self.session.deinit();

        var buffer: [64]u8 = undefined;
        if (!old) {
            try self.send(try sample.typedPacket(&buffer, .{ .request_network_settings = .{ .client_network_version = @intCast(protocol.protocol_version) } }));
            var packets = try self.session.ingest(try self.next());
            defer packets.deinit();
            try self.session.negotiateFromSettings(packets.next() orelse return error.NoPacket);
        }
        {
            var xuid: [20]u8 = undefined;
            const account = try std.fmt.bufPrint(&xuid, "{d}", .{2535400000000000 + @as(u64, seed)});
            const now = std.Io.Clock.real.now(io).toSeconds();
            const request = if (old) try oldRequest(gpa, key, account, now) else try sample.request(gpa, key, key, "Bench", account, now);
            defer gpa.free(request);
            const storage = try gpa.alloc(u8, request.len + 32);
            defer gpa.free(storage);
            try self.send(try bedwire.auth.login.encodeLoginPacket(if (old) old_protocol else protocol.protocol_version, storage, request, managed.limits));
        }
        {
            var packets = try self.session.ingest(try self.next());
            defer packets.deinit();
            try self.session.acceptServerHandshakePacket(gpa, packets.next() orelse return error.NoPacket, key.secret_key);
        }
        try self.send(try sample.typedPacket(&buffer, .{ .client_to_server_handshake = .{} }));
        try self.session.advance(.resource_packs);
        _ = try self.status();
        if (adapts and old) {
            try self.send(try control.encode(&buffer, control.FixedResourcePackClientResponse{ .status = .resource_pack_stack_finished }));
        } else {
            try self.send(try sample.typedPacket(&buffer, .{ .resource_pack_client_response = .{ .response = .{ .resource_pack_stack_finished = "" } } }));
        }
        try self.session.advance(.waiting_for_start_game);
        const runtime_id = try self.status();
        try self.session.advance(.spawn_ready);
        try self.send(try control.encode(&buffer, control.SetLocalPlayerAsInitialised{ .runtime_id = runtime_id }));
        try self.session.advance(.in_game);

        var message: [message_len]u8 = @splat('x');
        @memcpy(message[0..marker.len], marker);
        self.packet = if (old) blk: {
            const parts = .{ "\x09\x01\x00\x05Bench\x80\x01", message, "\x00\x00" };
            break :blk try std.mem.concat(gpa, u8, &.{ parts[0], &parts[1], parts[2] });
        } else try gpa.dupe(u8, try sample.typedPacket(&self.scratch, .{ .text = .{
            .localize = false,
            .body = .{ .author_and_message = .{ .message_type = .chat, .player_name = "Bench", .message = &message } },
            .senders_xuid = "",
            .platform_id = "",
            .filtered_message = null,
        } }));
        self.stamp = self.packet[std.mem.indexOf(u8, self.packet, marker).? + marker.len ..][0..16];
        return self;
    }

    fn destroy(self: *Peer) void {
        self.latencies.deinit(self.gpa);
        self.gpa.free(self.packet);
        self.session.deinit();
        self.pool.deinit();
        self.connection.destroy();
        self.gpa.destroy(self);
    }

    fn send(self: *Peer, packet: []const u8) !void {
        const frame = try self.session.encodeOne(packet);
        defer frame.release();
        try self.connection.send(frame.bytes, .reliable);
    }

    fn next(self: *Peer) ![]const u8 {
        return ((try net.receive(self.connection, 10_000)) orelse return error.ReplyTimedOut).data;
    }

    /// Waits for the next PlayStatus, which ends logging in and then spawning,
    /// and returns the runtime ID of a StartGame on the way.
    fn status(self: *Peer) !u64 {
        var runtime_id: u64 = 0;
        while (true) {
            var packets = try self.session.ingest(try self.next());
            defer packets.deinit();
            while (packets.next()) |packet| switch (packet.id) {
                2 => return runtime_id,
                11 => {
                    var r: protocol.Reader = try .init(packet.bytes, .{});
                    _ = try r.readVarU32();
                    _ = try r.readVarU64();
                    runtime_id = try r.readVarU64();
                },
                else => {},
            };
        }
    }

    fn run(self: *Peer) void {
        self.play() catch |err| {
            self.failed = err;
        };
    }

    fn play(self: *Peer) !void {
        var due = nowNs(self.io) + @intFromPtr(self) / 64 % tick_ns;
        while (due < self.until) {
            const now = nowNs(self.io);
            if (now >= due) {
                _ = std.fmt.bufPrint(self.stamp, "{x:0>16}", .{now}) catch unreachable;
                try self.send(self.packet);
                self.sent += 1;
                due += tick_ns;
                continue;
            }
            try self.take(@intCast((due - now) / std.time.ns_per_ms + 1));
        }
        for (0..100) |_| {
            if (self.received >= self.sent) return;
            try self.take(20);
        }
        return error.RepliesMissing;
    }

    fn take(self: *Peer, wait_ms: i64) !void {
        const message = (try net.receive(self.connection, wait_ms)) orelse return;
        var packets = try self.session.ingest(message.data);
        defer packets.deinit();
        const now = nowNs(self.io);
        while (packets.next()) |packet| {
            if (packet.id != 9) continue;
            const at = std.mem.indexOf(u8, packet.bytes, marker) orelse return error.UnexpectedReply;
            const then = try std.fmt.parseInt(u64, packet.bytes[at + marker.len ..][0..16], 16);
            self.received += 1;
            if (then >= self.record_from) try self.latencies.append(self.gpa, now - then);
        }
    }
};

fn oldRequest(gpa: std.mem.Allocator, key: Ecdsa.KeyPair, xuid: []const u8, now: i64) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const keys = [3]Ecdsa.KeyPair{ key, chainRoot(), try Ecdsa.KeyPair.generateDeterministic(@splat(42)) };
    var tokens: [3][]u8 = undefined;
    for (keys, &tokens, 0..) |signer, *token, i| {
        const payload = try std.fmt.allocPrint(arena, "{{\"iss\":\"Mojang\",\"exp\":{d},\"certificateAuthority\":true,\"identityPublicKey\":\"{s}\"," ++
            "\"extraData\":{{\"displayName\":\"Bench\",\"identity\":\"b1b01c3d-6df3-3635-b286-9a2cfbcf76be\",\"XUID\":\"{s}\"}}}}", .{ now + 3600, bedwire.auth.login.encodedPublicKey(keys[(i + 1) % 3].public_key), xuid });
        token.* = try bedwire.auth.login.sign(arena, signer, try keyHeader(arena, signer), payload, .{});
    }
    const chain = try std.fmt.allocPrint(arena, "{{\"chain\":[\"{s}\",\"{s}\",\"{s}\"]}}", .{ tokens[0], tokens[1], tokens[2] });
    const client_data = try bedwire.auth.login.sign(arena, key, try keyHeader(arena, key), "{\"SkinId\":\"old\",\"ServerAddress\":\"proxy\"}", .{});
    return bedwire.auth.encodeConnectionRequest(gpa, .{ .chain_data = chain, .client_data = client_data }, .{});
}

fn keyHeader(arena: std.mem.Allocator, key: Ecdsa.KeyPair) ![]u8 {
    return std.fmt.allocPrint(arena, "{{\"alg\":\"ES384\",\"x5u\":\"{s}\"}}", .{bedwire.auth.login.encodedPublicKey(key.public_key)});
}

pub fn run(env: anytype, with_plugin: bool) !void {
    try env.out.print(
        \\
        \\## Versions
        \\
        \\Players over RakNet with encryption, one {d} B chat message each, echoed, 20 times a second. 1 worker. Latency is
        \\there and back in microseconds and includes the load driver. Memory and allocations are the proxy's own.
        \\
        \\| players | setup | round trips/s | p50 | p95 | p99 | p99.9 | proxy CPU | CPU us/rt | allocs/rt | resident MiB | KiB per player |
        \\|---|---|---|---|---|---|---|---|---|---|---|---|
        \\
    , .{message_len});
    for ([_]usize{ 1, 50, 150, 500 }) |count| for (setups) |setup| {
        if (!with_plugin and !std.mem.eql(u8, setup.plugins, "versions")) continue;
        try measure(env, setup, count);
        try env.out.flush();
    };
}

fn measure(env: anytype, setup: Setup, count: usize) !void {
    const gpa = env.gpa;
    const io = env.io;
    var echo: managed.Backend = undefined;
    try echo.start(gpa, io);
    defer echo.deinit();
    var proxy: harness.Proxy = undefined;
    try env.startProxy(&proxy, .{ .backends = &.{echo.port()}, .managed = true, .plugins = setup.plugins });
    defer proxy.stop();
    const empty = try proxy.stats();

    const peers = try gpa.alloc(*Peer, count);
    defer gpa.free(peers);
    var joined: usize = 0;
    defer for (peers[0..joined]) |peer| peer.destroy();
    for (peers, 0..) |*peer, index| {
        const old = @as(f32, @floatFromInt(index % 2)) < setup.old_share * 2 - 0.5 or setup.old_share == 0.5 and index % 2 == 0;
        peer.* = try .join(gpa, io, proxy.address(), @intCast(index + 1), old);
        joined += 1;
    }

    const seconds: u64 = if (env.quick) 4 else 10;
    const start = nowNs(io) + std.time.ns_per_s;
    for (peers) |peer| {
        peer.record_from = start;
        peer.until = start + seconds * std.time.ns_per_s;
    }
    var group: std.Io.Group = .init;
    for (peers) |peer| try group.concurrent(io, Peer.run, .{peer});
    harness.sleepMs(io, 1_000);
    const before = try proxy.stats();
    const measured = nowNs(io);
    harness.sleepMs(io, @intCast((seconds - 1) * 1_000));
    const after = try proxy.stats();
    const wall_us: f64 = @floatFromInt((nowNs(io) - measured) / 1000);
    try group.await(io);

    var all: std.ArrayList(u64) = .empty;
    defer all.deinit(gpa);
    for (peers) |peer| {
        if (peer.failed) |err| return err;
        try all.appendSlice(gpa, peer.latencies.items);
    }
    std.mem.sortUnstable(u64, all.items, {}, std.sort.asc(u64));
    const at = struct {
        fn at(sorted: []const u64, part: f64) f64 {
            return @as(f64, @floatFromInt(sorted[@intFromFloat(part * @as(f64, @floatFromInt(sorted.len - 1)))])) / 1000;
        }
    }.at;
    const rate = @as(f64, @floatFromInt(all.items.len)) / @as(f64, @floatFromInt(seconds));
    const trips = rate * wall_us / 1e6;
    const cpu: f64 = @floatFromInt(after.cpu_us - before.cpu_us);
    try env.out.print("| {d} | {s} | {d:.0} | {d:.0} | {d:.0} | {d:.0} | {d:.0} | {d:.1}% | {d:.1} | {d:.2} | {d:.1} | {d:.0} |\n", .{
        count,                                                                   setup.name,                                   rate,
        at(all.items, 0.5),                                                      at(all.items, 0.95),                          at(all.items, 0.99),
        at(all.items, 0.999),                                                    cpu * 100 / wall_us,                          cpu / trips,
        @as(f64, @floatFromInt(after.allocations - before.allocations)) / trips, @as(f64, @floatFromInt(after.rss_kb)) / 1024, @as(f64, @floatFromInt(after.rss_kb -| empty.rss_kb)) / @as(f64, @floatFromInt(count)),
    });
}
