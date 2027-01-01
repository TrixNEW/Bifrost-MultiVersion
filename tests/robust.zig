//! Input nobody well-behaved sends: every fixture cut short, with bytes
//! changed, and with the host refusing memory. Nothing may crash, read
//! outside the packet or write outside what was reserved. Runs in every
//! build mode; Debug and ReleaseSafe turn any slip into a failure.
const std = @import("std");
const mv = @import("multiversion");
const options = @import("options");
const support = @import("support.zig");
const v419 = mv.v419;

const Run = struct {
    sink: support.Sink,
    data: []const u8,
    scratch: []u8,
    direction: mv.translate.Direction,
    stats: mv.translate.Stats = .{},

    const shared: v419.Shared = .{};

    fn init(direction: mv.translate.Direction) !Run {
        const allocator = std.testing.allocator;
        const io = std.testing.io;
        var dir = try std.Io.Dir.cwd().openDir(io, options.fixtures, .{});
        defer dir.close(io);
        const data = try dir.readFileAlloc(io, if (direction == .clientbound) "clientbound.bin" else "serverbound.bin", allocator, .unlimited);
        errdefer allocator.free(data);
        const scratch = try allocator.alloc(u8, 1 << 20);
        errdefer allocator.free(scratch);
        return .{ .sink = try .init(allocator, 8 << 20), .data = data, .scratch = scratch, .direction = direction };
    }

    fn deinit(self: *Run) void {
        self.sink.deinit();
        std.testing.allocator.free(self.data);
        std.testing.allocator.free(self.scratch);
    }

    /// The input is copied so that it ends where its memory does: one byte
    /// too far is out of bounds, not another fixture.
    fn feed(self: *Run, session: *v419.Session, input: []const u8) !void {
        const exact = self.scratch[self.scratch.len - input.len ..];
        @memcpy(exact, input);
        self.sink.reset();
        const abi_sink = self.sink.abiSink();
        const result = if (self.direction == .clientbound)
            v419.fromBackend(session, &self.stats, exact, &abi_sink)
        else
            v419.fromPlayer(session, &self.stats, exact, &abi_sink);
        // Only required packets and failures after a partial split close
        // the session when the policy is to drop other backend errors.
        if (self.direction == .clientbound and result == .fail and self.sink.packets.items.len == 0) {
            var reader: mv.wire.Reader = .init(input);
            const rule = v419.rules.clientbound[(try reader.header()) & mv.wire.id_mask];
            try std.testing.expect(rule != null and rule.?.required);
        }
        if (self.direction == .serverbound and result == .fail) try std.testing.expectEqual(@as(usize, 0), self.sink.packets.items.len);
        if (result == .pass) try std.testing.expectEqual(@as(usize, 0), self.sink.packets.items.len);
    }
};

const directions = [_]mv.translate.Direction{ .clientbound, .serverbound };

test "packets cut short are refused without harm" {
    for (directions) |direction| {
        var run: Run = try .init(direction);
        defer run.deinit();
        var fixture: support.Fixture = .{ .data = run.data };
        while (fixture.next()) |record| {
            // Every length for small packets, an even spread for large ones
            const step = @max(1, record.input.len / 64);
            var len: usize = 0;
            while (len < record.input.len) : (len += step) {
                var session: v419.Session = .init(&Run.shared);
                try run.feed(&session, record.input[0..len]);
            }
        }
    }
}

test "packets with changed bytes are handled without harm" {
    var random: std.Random.DefaultPrng = .init(0x1_16_100);
    const rand = random.random();
    const allocator = std.testing.allocator;
    const rounds: usize = options.fuzz_rounds;
    for (directions) |direction| {
        var run: Run = try .init(direction);
        defer run.deinit();
        var fixture: support.Fixture = .{ .data = run.data };
        // One session throughout, so that state built from broken input is
        // used by the packets after it
        var session: v419.Session = .init(&Run.shared);
        while (fixture.next()) |record| {
            if (record.input.len < 2) continue;
            const changed = try allocator.dupe(u8, record.input);
            defer allocator.free(changed);
            for (0..rounds) |_| {
                @memcpy(changed, record.input);
                for (0..rand.intRangeAtMost(usize, 1, 4)) |_| {
                    const at = rand.intRangeLessThan(usize, 1, changed.len);
                    changed[at] = switch (rand.uintLessThan(u8, 4)) {
                        0 => 0xff,
                        1 => 0,
                        2 => changed[at] ^ (@as(u8, 1) << rand.int(u3)),
                        else => rand.int(u8),
                    };
                }
                try run.feed(&session, changed);
            }
        }
    }
}

test "noise under every packet number is handled without harm" {
    var random: std.Random.DefaultPrng = .init(419);
    const rand = random.random();
    for (directions) |direction| {
        var run: Run = try .init(direction);
        defer run.deinit();
        var session: v419.Session = .init(&Run.shared);
        var buf: [256]u8 = undefined;
        for (0..1024) |id| {
            for (0..8) |_| {
                var w: mv.wire.Writer = .init(&buf);
                try w.vu32(@intCast(id));
                const len = rand.uintLessThan(usize, 200);
                rand.bytes(try w.room(len));
                try run.feed(&session, w.written());
            }
        }
    }
}

test "a host without memory to give loses packets, never the plugin" {
    for (directions) |direction| {
        var run: Run = try .init(direction);
        defer run.deinit();
        run.sink.fail_after = 0;
        var fixture: support.Fixture = .{ .data = run.data };
        while (fixture.next()) |record| {
            var session: v419.Session = .init(&Run.shared);
            try run.feed(&session, record.input);
            try std.testing.expectEqual(@as(usize, 0), run.sink.packets.items.len);
        }
        // With room for one packet, one that becomes several stops there
        run.sink.fail_after = 1;
        fixture = .{ .data = run.data };
        while (fixture.next()) |record| {
            var session: v419.Session = .init(&Run.shared);
            run.feed(&session, record.input) catch |err| {
                std.debug.print("{t} packet {d}\n", .{ direction, record.id });
                return err;
            };
            try std.testing.expect(run.sink.packets.items.len <= 1);
        }
    }
}

test "every native packet has a rule, and every rule a packet" {
    var missing: u32 = 0;
    for (mv.packets.native) |packet| {
        if (packet.clientbound and v419.rules.clientbound[packet.id] == null) {
            std.debug.print("no clientbound rule for {d} {s}\n", .{ packet.id, packet.name });
            missing += 1;
        }
    }
    for (v419.rules.clientbound, 0..) |rule, id| {
        if (rule == null) continue;
        const known = for (mv.packets.native) |packet| {
            if (packet.id == id) break std.mem.eql(u8, packet.name, rule.?.name);
        } else false;
        if (!known) {
            std.debug.print("clientbound rule {d} {s} names no native packet\n", .{ id, rule.?.name });
            missing += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), missing);
    for (v419.rules.clientbound ++ v419.rules.serverbound) |rule| {
        if (rule) |r| try std.testing.expect(std.mem.indexOf(u8, r.note, "TODO") == null);
    }
}
