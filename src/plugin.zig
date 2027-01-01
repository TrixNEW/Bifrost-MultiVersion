//! The plugin Bifrost loads: registers one adapter per older protocol and
//! keeps the settings and counters. Everything about a protocol itself is in
//! its own folder.
const std = @import("std");
const bifrost = @import("bifrost_plugin");
const mv = @import("multiversion");
const abi = bifrost.abi;
const v419 = mv.v419;
const Stats = mv.translate.Stats;

pub const manifest = @embedFile("plugin.toml");
pub const capabilities: abi.Capabilities = .{ .events = true, .commands = true, .packets = true, .protocols = true };

comptime {
    bifrost.exportPlugin(@This());
}

const allocator = std.heap.smp_allocator;
const io = std.Io.Threaded.global_single_threaded.io();

/// One worker's counters, on a cache line of their own: only that worker
/// writes them.
const Worker = struct {
    stats: Stats align(std.atomic.cache_line) = .{},
    logged: u32 = 0,
};

var host: bifrost.Host = undefined;
var config: mv.config.Config = .{};
var shared: v419.Shared = .{};
var workers: []Worker = &.{};
var open_sessions: std.atomic.Value(u32) = .init(0);

pub fn init(api: bifrost.Host) !void {
    host = api;
    try loadConfig();
    shared = .{
        .policy = config.on_untranslatable,
        .raw_block_entities = config.raw_block_entities,
        .custom_block = v419.standIn(config.custom_block.slice()) orelse {
            host.log(.err, "{s}: custom_block names no block: {s}", .{ mv.config.path, config.custom_block.slice() });
            return error.Failed;
        },
    };
    workers = try allocator.alloc(Worker, @max(host.workerCount(), 1));
    @memset(workers, .{});
    errdefer deinit();

    if (config.protocols.v419) {
        try host.registerProtocol(.{
            .protocol = v419.protocol,
            .flags = v419.flags,
            .raknet_version = v419.raknet_version,
            .open = open,
            .close = close,
            .translate = translate,
        });
        try host.on(.player_authenticated, completeLogin);
        host.log(.info, "Minecraft {s} (protocol {d}) clients can join", .{ v419.minecraft_version, v419.protocol });
    } else host.log(.info, "no older protocol is enabled in {s}", .{mv.config.path});
    try host.commandWith("multiversion", .{ .description = "Shows what the MultiVersion plugin translated", .permission = .admin }, report);
}

pub fn deinit() void {
    allocator.free(workers);
    workers = &.{};
}

fn loadConfig() !void {
    const text = std.Io.Dir.cwd().readFileAlloc(io, mv.config.path, allocator, .limited(1 << 16)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => {
            host.log(.err, "could not read {s}: {t}", .{ mv.config.path, err });
            return error.Failed;
        },
    };
    defer allocator.free(text);
    var failure: mv.config.Failure = .{};
    config = mv.config.parse(text, &failure) catch |err| {
        host.log(.err, "{s} line {d}: {t}", .{ mv.config.path, failure.line, err });
        return error.Failed;
    };
}

fn worker(index: u32) *Worker {
    return &workers[@min(index, workers.len - 1)];
}

fn open(_: ?*anyopaque, session: *const abi.ProtocolSession, state: *?*anyopaque) callconv(.c) abi.Status {
    if (session.protocol != v419.protocol) return .invalid_argument;
    const count = open_sessions.fetchAdd(1, .monotonic);
    if (config.max_sessions != 0 and count >= config.max_sessions) {
        _ = open_sessions.fetchSub(1, .monotonic);
        return .busy;
    }
    const created = allocator.create(v419.Session) catch {
        _ = open_sessions.fetchSub(1, .monotonic);
        return .failed;
    };
    created.* = .init(&shared);
    state.* = created;
    worker(session.worker).stats.sessions_opened += 1;
    return .ok;
}

fn close(_: ?*anyopaque, state: ?*anyopaque) callconv(.c) void {
    const session: *v419.Session = @ptrCast(@alignCast(state orelse return));
    allocator.destroy(session);
    _ = open_sessions.fetchSub(1, .monotonic);
    // Close runs on the session's worker, but is not told which: the count
    // of closed sessions is kept apart from the per-worker ones
    _ = closed_sessions.fetchAdd(1, .monotonic);
}

var closed_sessions: std.atomic.Value(u64) = .init(0);

fn translate(_: ?*anyopaque, call: *const abi.Translation) callconv(.c) abi.TranslateResult {
    const session: *v419.Session = @ptrCast(@alignCast(call.state orelse return .fail));
    const mine = worker(call.worker);
    const failures = mine.stats.malformed + mine.stats.untranslatable;
    const result = switch (call.direction) {
        .from_player => v419.fromPlayer(session, &mine.stats, call.bytes.slice(), call.sink),
        .from_backend => v419.fromBackend(session, &mine.stats, call.bytes.slice(), call.sink),
        else => return .fail,
    };
    if (config.log_failures and mine.stats.malformed + mine.stats.untranslatable != failures) {
        // The packet's number and direction only: its contents are the player's
        mine.logged += 1;
        if (mine.logged <= 16 or mine.logged % 1024 == 0) host.log(.warn, "could not translate packet {d} {s} a {s} client ({d} on this worker so far)", .{
            call.id,
            if (call.direction == .from_player) "from" else "for",
            v419.minecraft_version,
            mine.logged,
        });
    }
    return switch (result) {
        .pass => .pass,
        .handled => .handled,
        .fail => .fail,
    };
}

/// Before the backend hears of a player: their login says everything a current
/// client's does.
fn completeLogin(event: *const bifrost.Event, _: ?*bifrost.TransferDecision) void {
    const protocol = host.playerProtocol(event.player) catch return;
    if (protocol != v419.protocol) return;
    fillClientData(event.player) catch |err| host.log(.warn, "could not complete a {s} client's login: {t}", .{ v419.minecraft_version, err });
}

fn fillClientData(player: bifrost.Player) !void {
    const whole = try v419.completeClientData(allocator, try host.clientData(player));
    defer allocator.free(whole);
    try host.setClientData(player, whole);
}

fn totals() Stats {
    var sum: Stats = .{};
    // Read while the workers count: close to exact, never torn on the 64-bit
    // machines this runs on
    for (workers) |*each| sum.add(each.stats);
    sum.sessions_closed = closed_sessions.load(.monotonic);
    return sum;
}

fn report(command: *const bifrost.Command) void {
    const sum = totals();
    var buffer: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "MultiVersion: {d} sessions open, {d} opened, {d} closed. Packets: {d} unchanged, {d} translated, {d} dropped, {d} unknown, {d} untranslatable, {d} malformed. {d} stand-ins shown, {d} registry mismatches.", .{
        open_sessions.load(.monotonic), sum.sessions_opened,     sum.sessions_closed,
        sum.passed,                     sum.translated,          sum.dropped,
        sum.unknown,                    sum.untranslatable,      sum.malformed,
        sum.fallbacks,                  sum.registry_mismatches,
    }) catch return;
    host.message(command.player, text) catch host.log(.info, "{s}", .{text});
}
