//! Compares every translation with what go-multiversion produced for the same
//! input. The fixtures come from tools/oracle at a pinned revision.
const std = @import("std");
const mv = @import("multiversion");
const options = @import("options");
const support = @import("support.zig");
const v419 = mv.v419;

const Record = struct {
    id: u32,
    seed: u32,
    input: []const u8,
    /// Null where the reference itself failed on the input
    outputs: ?[]const []const u8,
};

const Fixture = struct {
    data: []const u8,
    pos: usize = 0,
    outputs: [64][]const u8 = undefined,

    fn word(self: *Fixture) u32 {
        defer self.pos += 4;
        return std.mem.readInt(u32, self.data[self.pos..][0..4], .little);
    }

    fn blob(self: *Fixture) []const u8 {
        const len = self.word();
        defer self.pos += len;
        return self.data[self.pos..][0..len];
    }

    fn next(self: *Fixture) ?Record {
        if (self.pos >= self.data.len) return null;
        var record: Record = .{ .id = self.word(), .seed = self.word(), .input = self.blob(), .outputs = null };
        const count = self.word();
        if (count == std.math.maxInt(u32)) return record;
        for (self.outputs[0..count]) |*out| out.* = self.blob();
        record.outputs = self.outputs[0..count];
        return record;
    }
};

const Tally = struct { pass: u32 = 0, fail: u32 = 0, skipped: u32 = 0 };

fn run(comptime direction: mv.translate.Direction, comptime file: []const u8) !void {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var dir = try std.Io.Dir.cwd().openDir(io, options.fixtures, .{});
    defer dir.close(io);
    const data = try dir.readFileAlloc(io, file, allocator, .unlimited);
    defer allocator.free(data);

    var sink: support.Sink = try .init(allocator, 8 << 20);
    defer sink.deinit();
    const abi_sink = sink.abiSink();
    const shared: v419.Shared = .{};
    const table = if (direction == .clientbound) &v419.rules.clientbound else &v419.rules.serverbound;
    const target: @TypeOf(sink.packets.items[0].target) = if (direction == .clientbound) .player else .backend;

    var tallies: [1024]Tally = @splat(.{});
    var fixture: Fixture = .{ .data = data };
    var shown: u32 = 0;
    while (fixture.next()) |record| {
        const tally = &tallies[record.id];
        const rule = table[record.id];
        const expected = record.outputs orelse {
            tally.skipped += 1;
            continue;
        };
        if (rule != null and rule.?.deviates.len != 0) {
            tally.skipped += 1;
            continue;
        }
        sink.reset();
        var session: v419.Session = .init(&shared);
        var stats: mv.translate.Stats = .{};
        const result = if (direction == .clientbound)
            v419.fromBackend(&session, &stats, record.input, &abi_sink)
        else
            v419.fromPlayer(&session, &stats, record.input, &abi_sink);
        var ok = result != .fail;
        if (ok) switch (result) {
            .pass => ok = expected.len == 1 and std.mem.eql(u8, expected[0], record.input),
            else => {
                ok = sink.packets.items.len == expected.len;
                if (ok) for (expected, 0..) |want, index| {
                    if (sink.packets.items[index].target != target or !std.mem.eql(u8, want, sink.bytes(index))) ok = false;
                };
            },
        };
        if (!ok and result == .handled and sink.packets.items.len == 1 and expected.len == 1) {
            ok = if (direction == .clientbound and record.id == 11)
                startGameMatches(expected[0], sink.bytes(0))
            else if (direction == .clientbound and record.id == 162)
                // No component items are passed on, where the reference
                // passes on every one the backend has
                std.mem.eql(u8, sink.bytes(0), &.{ 0xa2, 0x01, 0x00 })
            else
                meantToDiffer(direction, record.id, expected[0], sink.bytes(0));
        }
        if (ok) {
            tally.pass += 1;
            continue;
        }
        tally.fail += 1;
        if (options.only == record.id and shown < 3) {
            shown += 1;
            std.debug.print("\n{t} {d} seed {d}: result {t}, {d} packets, expected {d}\n  in   {x}\n", .{ direction, record.id, record.seed, result, sink.packets.items.len, expected.len, record.input });
            for (expected, 0..) |want, index| {
                std.debug.print("  want {x}\n", .{want});
                if (index < sink.packets.items.len) {
                    const got = sink.bytes(index);
                    std.debug.print("  got  {x}\n", .{got});
                    const at = std.mem.indexOfDiff(u8, want, got) orelse 0;
                    std.debug.print("  first difference at byte {d}\n", .{at});
                }
            }
        }
    }

    var failed: u32 = 0;
    for (tallies, 0..) |tally, id| {
        if (tally.fail == 0) continue;
        failed += 1;
        const name = if (table[id]) |rule| rule.name else "no rule";
        std.debug.print("{t} {d} {s}: {d} of {d} differ from the reference\n", .{ direction, id, name, tally.fail, tally.fail + tally.pass });
    }
    if (failed != 0) return error.DiffersFromReference;
}

/// Single bytes where this plugin differs from the reference on purpose. The
/// rest of such a packet is still held to the reference.
fn meantToDiffer(direction: mv.translate.Direction, id: u32, want: []const u8, got: []const u8) bool {
    if (want.len != got.len) return false;
    const at = std.mem.indexOfDiff(u8, want, got) orelse return true;
    if (!std.mem.eql(u8, want[at + 1 ..], got[at + 1 ..])) return false;
    return switch (direction) {
        // Abilities: the automatic jumping flag is left set, as it is the
        // player's own setting and 1.16.100 servers always sent it
        .clientbound => id == 187 and at == 1 and got[at] == want[at] | 0x20,
        .serverbound => false,
    };
}

/// The game start differs from the reference in three places, on purpose, and
/// must equal it everywhere else:
/// - the spawn biome type is passed on as it is; the reference adds 3, which
///   no 1.16.100 server did;
/// - the movement mode is "with rewind" when the backend rewinds, so that the
///   client accepts its corrections; the reference always says "without";
/// - the block list is empty, as 1.16.100 takes entries there as additions to
///   its own table; the reference sends its whole table.
fn startGameMatches(want: []const u8, got: []const u8) bool {
    var w: usize = 0;
    var g: usize = 0;
    var singles: u32 = 0;
    while (g < got.len and w < want.len) {
        if (want[w] == got[g]) {
            w += 1;
            g += 1;
            continue;
        }
        if (singles < 2 and w + 10 <= want.len and g + 10 <= got.len) {
            const biome = std.mem.readInt(u16, got[g..][0..2], .little) +% 3 == std.mem.readInt(u16, want[w..][0..2], .little);
            const movement = got[g] == 2 and want[w] == 1 and got[g + 1] == want[w + 1];
            if ((biome or movement) and std.mem.eql(u8, want[w + 2 ..][0..8], got[g + 2 ..][0..8])) {
                singles += 1;
                w += 2;
                g += 2;
                continue;
            }
        }
        // The block list: one zero here, and everything after it as in the reference
        if (got[g] != 0) return false;
        const tail = got[g + 1 ..];
        return tail.len > 1000 and std.mem.endsWith(u8, want, tail);
    }
    return false;
}

test "clientbound packets match go-multiversion" {
    try run(.clientbound, "clientbound.bin");
}

test "serverbound packets match go-multiversion" {
    try run(.serverbound, "serverbound.bin");
}

/// Whether two packets carrying a form say the same thing: the ID must be
/// equal, and the JSON equal as a value, since the reference writes its keys
/// in another order.
fn sameForm(allocator: std.mem.Allocator, want: []const u8, got: []const u8) !bool {
    var sides: [2]std.json.Parsed(std.json.Value) = undefined;
    for ([_][]const u8{ want, got }, &sides) |bytes, *side| {
        var r: mv.wire.Reader = .init(bytes);
        if (try r.header() != 100 or try r.vu32() != 7) return false;
        const text = try r.str();
        if (!r.done()) return false;
        side.* = std.json.parseFromSlice(std.json.Value, allocator, text, .{}) catch {
            // Neither side touches what is not JSON
            return std.mem.eql(u8, want, got);
        };
    }
    defer for (sides) |side| side.deinit();
    return sameValue(sides[0].value, sides[1].value);
}

fn sameValue(a: std.json.Value, b: std.json.Value) bool {
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    return switch (a) {
        .null => true,
        .bool => |v| v == b.bool,
        .integer => |v| v == b.integer,
        .float => |v| v == b.float,
        .number_string => |v| std.mem.eql(u8, v, b.number_string),
        .string => |v| std.mem.eql(u8, v, b.string),
        .array => |v| v.items.len == b.array.items.len and for (v.items, b.array.items) |x, y| {
            if (!sameValue(x, y)) break false;
        } else true,
        .object => |v| v.count() == b.object.count() and blk: {
            var it = v.iterator();
            while (it.next()) |entry| {
                const other = b.object.get(entry.key_ptr.*) orelse break :blk false;
                if (!sameValue(entry.value_ptr.*, other)) break :blk false;
            }
            break :blk true;
        },
    };
}

test "packets translated by meaning match go-multiversion" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var dir = try std.Io.Dir.cwd().openDir(io, options.fixtures, .{});
    defer dir.close(io);
    const data = try dir.readFileAlloc(io, "cases.bin", allocator, .unlimited);
    defer allocator.free(data);
    var sink: support.Sink = try .init(allocator, 1 << 16);
    defer sink.deinit();
    const abi_sink = sink.abiSink();
    const shared: v419.Shared = .{};

    var fixture: Fixture = .{ .data = data };
    var failed: u32 = 0;
    var count: u32 = 0;
    while (fixture.next()) |record| : (count += 1) {
        const expected = record.outputs.?;
        sink.reset();
        var session: v419.Session = .init(&shared);
        var stats: mv.translate.Stats = .{};
        const result = v419.fromBackend(&session, &stats, record.input, &abi_sink);
        var ok = result == .handled and sink.packets.items.len == expected.len;
        if (ok) for (expected, 0..) |want, index| {
            const got = sink.bytes(index);
            if (std.mem.eql(u8, want, got)) continue;
            if (record.id == 100 and try sameForm(allocator, want, got)) continue;
            ok = false;
        };
        if (ok) continue;
        failed += 1;
        std.debug.print("\ncase {d} (packet {d}): result {t}, {d} packets, expected {d}\n  in   {x}\n", .{ record.seed, record.id, result, sink.packets.items.len, expected.len, record.input });
        for (expected) |want| std.debug.print("  want {x}\n", .{want});
        for (0..sink.packets.items.len) |index| std.debug.print("  got  {x}\n", .{sink.bytes(index)});
    }
    try std.testing.expect(count >= 31);
    if (failed != 0) return error.DiffersFromReference;
}
