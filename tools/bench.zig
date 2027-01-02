//! What translating costs, without a proxy or a network around it. Inputs are
//! the recorded native and 1.16.100 packets in fixtures/, plus a chunk of
//! varied terrain. The translations are given no allocator, so there are no
//! allocations to count; the one per session is in src/plugin.zig.
//!
//!     zig build bench -Doptimize=ReleaseFast
const std = @import("std");
const mv = @import("multiversion");
const abi = @import("bifrost_plugin").abi;
const options = @import("options");
const support = @import("support");
const v419 = mv.v419;
const blocks = v419.tables.blocks;
const Direction = mv.translate.Direction;

/// Hands out the same memory every time and looks at nothing, so that only
/// translating is measured.
const Null = struct {
    scratch: []u8,
    bytes: u64 = 0,

    fn sink(self: *Null) abi.PacketSink {
        return .{ .context = self, .reserve = reserve, .commit = commit };
    }

    fn reserve(context: *anyopaque, capacity: usize) callconv(.c) ?[*]u8 {
        const self: *Null = @ptrCast(@alignCast(context));
        return if (capacity > self.scratch.len) null else self.scratch.ptr;
    }

    fn commit(context: *anyopaque, _: abi.PacketTarget, len: usize) callconv(.c) abi.Status {
        const self: *Null = @ptrCast(@alignCast(context));
        self.bytes += len;
        return .ok;
    }
};

const Inputs = [1024]std.ArrayList([]const u8);
var inputs: [2]Inputs = @splat(@splat(.empty));

/// How often a player in a fight gets or sends each packet, of a hundred or so.
const Share = struct { u10, u32 };
const clientbound_mix = [_]Share{
    .{ 111, 30 }, .{ 18, 20 }, .{ 39, 8 },  .{ 123, 6 }, .{ 44, 5 }, .{ 27, 4 }, .{ 40, 3 }, .{ 21, 3 }, .{ 25, 2 },
    .{ 29, 2 },   .{ 50, 2 },  .{ 115, 2 }, .{ 108, 2 }, .{ 31, 1 }, .{ 9, 1 },  .{ 58, 1 },
};
const serverbound_mix = [_]Share{ .{ 144, 80 }, .{ 44, 6 }, .{ 30, 5 }, .{ 36, 4 }, .{ 123, 3 }, .{ 31, 2 } };

const shared: v419.Shared = .{};

fn translate(direction: Direction, session: *v419.Session, stats: *mv.translate.Stats, bytes: []const u8, sink: *const abi.PacketSink) void {
    const result = if (direction == .clientbound) v419.fromBackend(session, stats, bytes, sink) else v419.fromPlayer(session, stats, bytes, sink);
    std.mem.doNotOptimizeAway(result);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    var dir = try std.Io.Dir.cwd().openDir(io, options.fixtures, .{});
    defer dir.close(io);
    for ([_][]const u8{ "clientbound.bin", "serverbound.bin" }, &inputs) |file, *into| {
        var fixture: support.Fixture = .{ .data = try dir.readFileAlloc(io, file, gpa, .unlimited) };
        while (fixture.next()) |record| try into[record.id].append(gpa, record.input);
    }
    inputs[0][58].clearRetainingCapacity();
    try inputs[0][58].append(gpa, try terrain(gpa));

    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &buffer);
    const out = &stdout.interface;
    try out.print("# Translation cost\n\n{t} build, one thread unless stated. A session is {d} bytes.\n", .{ @import("builtin").mode, @sizeOf(v419.Session) });
    for ([_]Direction{ .clientbound, .serverbound }, [_][]const Share{ &clientbound_mix, &serverbound_mix }) |direction, mix| {
        try out.print("\n## {t}, by packet\n\nZero bytes out is a packet sent on as it came, or not at all.\n\n| packet | bytes in | bytes out | ns |\n|---|---|---|---|\n", .{direction});
        for (mix) |share| try one(io, out, gpa, direction, share[0]);
        for (if (direction == .clientbound) &[_]u10{ 11, 12, 13, 49, 52, 63, 76, 100, 145, 320 } else &[_]u10{ 33, 77, 147 }) |id| try one(io, out, gpa, direction, id);
        try out.flush();
    }
    try out.print("\n## Fight mix, by sessions\n\nPercentiles include about {d} ns of reading the clock.\n\n| direction | sessions | threads | packets/s | ns per packet | p50 | p95 | p99 | p99.9 |\n|---|---|---|---|---|---|---|---|---|\n", .{clockCost(io)});
    for ([_]Direction{ .clientbound, .serverbound }) |direction| for ([_]usize{ 1, 50, 150, 500 }) |sessions| for ([_]usize{ 1, 4 }) |threads| {
        if (threads > sessions) continue;
        try load(io, out, gpa, direction, sessions, threads);
        try out.flush();
    };
}

fn now(io: std.Io) u64 {
    return @intCast(std.Io.Clock.awake.now(io).nanoseconds);
}

fn clockCost(io: std.Io) u64 {
    const started = now(io);
    for (0..100_000) |_| std.mem.doNotOptimizeAway(now(io));
    return (now(io) - started) / 100_000;
}

fn one(io: std.Io, out: *std.Io.Writer, gpa: std.mem.Allocator, direction: Direction, id: u10) !void {
    const records = inputs[@backingInt(direction)][id].items;
    const rule = (if (direction == .clientbound) &v419.rules.clientbound else &v419.rules.serverbound)[id].?;
    if (records.len == 0) return error.NoFixture;
    var null_sink: Null = .{ .scratch = try gpa.alloc(u8, 8 << 20) };
    defer gpa.free(null_sink.scratch);
    const sink = null_sink.sink();
    var session: v419.Session = .init(&shared);
    var stats: mv.translate.Stats = .{};
    var size: usize = 0;
    for (records) |record| size += record.len;
    var best: f64 = std.math.floatMax(f64);
    var rounds: usize = 1;
    var samples: usize = 0;
    while (samples < 7) {
        null_sink.bytes = 0;
        const started = now(io);
        for (0..rounds) |_| for (records) |record| translate(direction, &session, &stats, record, &sink);
        const spent = now(io) - started;
        if (spent < 5 * std.time.ns_per_ms) {
            rounds *= 2;
            continue;
        }
        samples += 1;
        best = @min(best, @as(f64, @floatFromInt(spent)) / @as(f64, @floatFromInt(rounds * records.len)));
    }
    try out.print("| {s} | {d} | {d} | {d:.0} |\n", .{ rule.name, size / records.len, null_sink.bytes / (rounds * records.len), best });
}

const Worker = struct {
    io: std.Io,
    direction: Direction,
    sessions: []v419.Session,
    order: []const []const u8,
    sink: Null,
    samples: []u32,
    packets: u64 = 0,
    spent: u64 = 0,

    fn run(self: *Worker) void {
        const sink = self.sink.sink();
        var stats: mv.translate.Stats = .{};
        // Every packet goes to another session, as it would under load
        for (0..self.samples.len * 4) |index| translate(self.direction, &self.sessions[index % self.sessions.len], &stats, self.order[index % self.order.len], &sink);
        const started = now(self.io);
        for (0..self.samples.len * 4) |index| translate(self.direction, &self.sessions[index % self.sessions.len], &stats, self.order[index % self.order.len], &sink);
        self.spent = now(self.io) - started;
        self.packets = self.samples.len * 4;
        for (self.samples, 0..) |*sample, index| {
            const before = now(self.io);
            translate(self.direction, &self.sessions[index % self.sessions.len], &stats, self.order[index % self.order.len], &sink);
            sample.* = @intCast(@min(now(self.io) - before, std.math.maxInt(u32)));
        }
        std.mem.doNotOptimizeAway(stats);
    }
};

fn load(io: std.Io, out: *std.Io.Writer, gpa: std.mem.Allocator, direction: Direction, count: usize, threads: usize) !void {
    const per_thread = 200_000;
    var order: std.ArrayList([]const u8) = .empty;
    defer order.deinit(gpa);
    var random: std.Random.DefaultPrng = .init(419);
    for (@as([]const Share, if (direction == .clientbound) &clientbound_mix else &serverbound_mix)) |share| for (0..share[1] * 16) |_| {
        const records = inputs[@backingInt(direction)][share[0]].items;
        try order.append(gpa, records[random.random().uintLessThan(usize, records.len)]);
    };
    random.random().shuffle([]const u8, order.items);

    const sessions = try gpa.alloc(v419.Session, count);
    for (sessions) |*session| session.* = .init(&shared);
    const samples = try gpa.alloc(u32, per_thread * threads);
    defer gpa.free(samples);
    const workers = try gpa.alloc(Worker, threads);
    const handles = try gpa.alloc(std.Thread, threads);
    for (workers, 0..) |*worker, index| worker.* = .{
        .io = io,
        .direction = direction,
        .sessions = sessions[count * index / threads .. count * (index + 1) / threads],
        .order = order.items,
        .sink = .{ .scratch = try gpa.alloc(u8, 1 << 20) },
        .samples = samples[index * per_thread ..][0..per_thread],
    };
    for (workers, handles) |*worker, *handle| handle.* = try std.Thread.spawn(.{}, Worker.run, .{worker});
    for (handles) |handle| handle.join();

    var rate: f64 = 0;
    for (workers) |worker| rate += @as(f64, @floatFromInt(worker.packets)) * 1e9 / @as(f64, @floatFromInt(worker.spent));
    std.mem.sortUnstable(u32, samples, {}, std.sort.asc(u32));
    const at = struct {
        fn at(sorted: []const u32, thousandths: usize) u32 {
            return sorted[@min(sorted.len * thousandths / 1000, sorted.len - 1)];
        }
    }.at;
    try out.print("| {t} | {d} | {d} | {d:.0} | {d:.0} | {d} | {d} | {d} | {d} |\n", .{
        direction,        count,            threads,          rate,             1e9 * @as(f64, @floatFromInt(threads)) / rate,
        at(samples, 500), at(samples, 950), at(samples, 990), at(samples, 999),
    });
}

/// A chunk as the overworld has them: stone below, four sections of varied
/// terrain, air above, and biomes.
fn terrain(gpa: std.mem.Allocator) ![]const u8 {
    var random: std.Random.DefaultPrng = .init(1);
    var body: support.ChunkBuilder = .{ .gpa = gpa };
    for (0..8) |index| {
        try body.bytes(&.{ 9, 1, @bitCast(@as(i8, @intCast(index)) - 4) });
        if (index < 4) {
            try body.uniform(1);
            continue;
        }
        var palette: [14]i32 = undefined;
        for (&palette) |*block| block.* = random.random().intRangeLessThan(i32, 0, blocks.native_count);
        var cells: [4096]support.ChunkBuilder.Cell = undefined;
        for (&cells, 0..) |*cell, at| cell.* = .{ @intCast(at), random.random().uintLessThan(u32, palette.len) };
        try body.paletted(4, &palette, &cells);
    }
    for (0..24) |_| try body.uniform(1);
    try body.byte(0);

    var packet: support.ChunkBuilder = .{ .gpa = gpa };
    try packet.byte(58);
    for (0..3) |_| try packet.vi32(0);
    try packet.vu32(8);
    try packet.bytes(&.{ 0, 0, 0 });
    try packet.vu32(@intCast(body.list.items.len));
    try packet.bytes(body.list.items);
    try packet.byte(0);
    return packet.list.items;
}
