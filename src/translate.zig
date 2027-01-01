//! The frame every protocol version is written against: a table with one rule
//! per packet and direction, and the loop that applies it to one packet.
const std = @import("std");
const abi = @import("bifrost_plugin").abi;
const wire = @import("wire.zig");

pub const Error = wire.Error;

/// How far a packet is from its native form. The compatibility matrix reports
/// this for every packet and direction.
pub const Class = enum {
    /// Same bytes in both protocols
    identical,
    /// Same body under another packet ID
    id_remap,
    /// Fields added, removed, reordered or encoded differently
    structural,
    /// Values mean something else: block, item, sound or entity numbers
    semantic,
    /// Needs what earlier packets of the session said
    stateful,
    /// Has no counterpart, and is dropped or answered by the adapter
    unsupported,
};

pub const Direction = enum { clientbound, serverbound };

pub const Result = enum { pass, handled, fail };

/// What the adapter does when the backend sends something it cannot express.
pub const Policy = enum { drop, disconnect };

pub const Stats = struct {
    /// Packets that went through unchanged
    passed: u64 = 0,
    /// Packets rewritten for the other side
    translated: u64 = 0,
    /// Packets the other protocol has no place for
    dropped: u64 = 0,
    /// Packets with no rule at all: a protocol newer than this build
    unknown: u64 = 0,
    /// Packets from the backend that could not be read or did not fit
    untranslatable: u64 = 0,
    /// Packets from the client that could not be read, which end its session
    malformed: u64 = 0,
    /// Blocks, items and similar shown as a stand-in
    fallbacks: u64 = 0,
    /// Joins to a backend whose item numbers differ from the ones this build
    /// knows, so that the session shows no items, or with a block whose states
    /// it cannot count, so the session is closed
    registry_mismatches: u64 = 0,
    sessions_opened: u64 = 0,
    sessions_closed: u64 = 0,

    /// Only the owning worker increments a counter. Commands on any worker
    /// can read it concurrently without a read-modify-write on the hot path.
    pub fn bump(self: *Stats, comptime field: std.meta.FieldEnum(Stats)) void {
        const counter = &@field(self, @tagName(field));
        @atomicStore(u64, counter, @atomicLoad(u64, counter, .monotonic) +% 1, .monotonic);
    }

    pub fn addSnapshot(self: *Stats, other: *const Stats) void {
        inline for (@typeInfo(Stats).@"struct".field_names) |name| {
            @field(self, name) +%= @atomicLoad(u64, &@field(other, name), .monotonic);
        }
    }
};

/// The largest packet Bifrost takes. A large one is not refused for the room
/// it might have needed.
const max_packet = (2 << 20) - 5;

pub const Out = struct {
    sink: *const abi.PacketSink,

    pub fn begin(self: Out, capacity: usize) Error!wire.Writer {
        const memory = self.sink.reserve(self.sink.context, capacity) orelse return error.NoSpace;
        return .init(memory[0..capacity]);
    }

    pub fn commit(self: Out, target: abi.PacketTarget, writer: *const wire.Writer) Error!void {
        if (self.sink.commit(self.sink.context, target, writer.pos) != .ok) return error.NoSpace;
    }
};

pub fn Rules(comptime Session: type) type {
    return struct {
        pub const Table = [wire.id_mask + 1]?Rule;

        pub const Ctx = struct {
            session: *Session,
            out: Out,
            stats: *Stats,
            direction: Direction,
            /// The header of the packet being translated
            head: u32,
            /// Set by a rewrite that finds its packet has nothing to say to the
            /// other side, so that nothing is sent
            skip: bool = false,
            committed: bool = false,

            /// Starts a packet with `id` and the sub-client bits of the input.
            pub fn begin(self: *const Ctx, id: u32, capacity: usize) Error!wire.Writer {
                var w = try self.out.begin(@min(capacity, max_packet) + 5);
                try w.vu32((self.head & ~wire.id_mask) | id);
                return w;
            }

            /// Sends a finished packet on, in the direction the input was going.
            pub fn send(self: *Ctx, w: *const wire.Writer) Error!void {
                try self.out.commit(if (self.direction == .clientbound) .player else .backend, w);
                self.committed = true;
            }

            /// Sends a finished packet back to where the input came from.
            pub fn reply(self: *Ctx, w: *const wire.Writer) Error!void {
                try self.out.commit(if (self.direction == .clientbound) .backend else .player, w);
                self.committed = true;
            }
        };

        pub const Rewrite = struct {
            /// The packet's ID on the other side, when it differs
            id: ?u32 = null,
            /// How much larger the output can get than one and a half times the
            /// input, which covers what re-encoding values costs
            slack: u32 = 64,
            body: *const fn (*Ctx, wire.Pipe) Error!void,
        };

        pub const Action = union(enum) {
            pass,
            drop,
            rewrite: Rewrite,
            custom: *const fn (*Ctx, *wire.Reader) Error!void,
        };

        pub const Rule = struct {
            name: []const u8,
            class: Class,
            action: Action,
            // A session cannot continue without this packet.
            required: bool = false,
            /// Why, for anything a reader of the matrix would ask about
            note: []const u8 = "",
            /// Set where the output is meant to differ from go-multiversion's
            deviates: []const u8 = "",
        };

        /// Applies the rule for one packet. A failed split closes the session
        /// so the host discards the complete batch, including earlier parts.
        pub fn apply(rules: *const Table, session: *Session, stats: *Stats, direction: Direction, default_policy: Policy, bytes: []const u8, sink: *const abi.PacketSink) Result {
            var r: wire.Reader = .init(bytes);
            const head = r.header() catch return bad(stats, direction, default_policy);
            const rule = rules[head & wire.id_mask] orelse {
                stats.bump(.unknown);
                return .handled;
            };
            const policy: Policy = if (rule.required) .disconnect else default_policy;
            var ctx: Ctx = .{ .session = session, .out = .{ .sink = sink }, .stats = stats, .direction = direction, .head = head };
            switch (rule.action) {
                .pass => {
                    stats.bump(.passed);
                    return .pass;
                },
                .drop => {
                    stats.bump(.dropped);
                    return .handled;
                },
                .rewrite => |rewrite| {
                    var w = ctx.begin(rewrite.id orelse head & wire.id_mask, bytes.len + bytes.len / 2 + rewrite.slack) catch return bad(stats, direction, policy);
                    rewrite.body(&ctx, .{ .r = &r, .w = &w }) catch return bad(stats, direction, policy);
                    if (ctx.skip) {
                        stats.bump(.dropped);
                        return .handled;
                    }
                    ctx.send(&w) catch return bad(stats, direction, policy);
                },
                .custom => |run| {
                    run(&ctx, &r) catch return bad(stats, direction, if (ctx.committed) .disconnect else policy);
                    if (ctx.skip) {
                        stats.bump(.dropped);
                        return .handled;
                    }
                },
            }
            stats.bump(.translated);
            return .handled;
        }

        fn bad(stats: *Stats, direction: Direction, policy: Policy) Result {
            if (direction == .serverbound) {
                stats.bump(.malformed);
                return .fail;
            }
            stats.bump(.untranslatable);
            return if (policy == .disconnect) .fail else .handled;
        }

        pub const Entry = struct { u32, Rule };

        pub fn table(comptime entries: []const Entry) Table {
            @setEvalBranchQuota(100_000);
            var out: Table = @splat(null);
            for (entries) |entry| {
                if (out[entry[0]] != null) @compileError(std.fmt.comptimePrint("packet {d} has two rules", .{entry[0]}));
                out[entry[0]] = entry[1];
            }
            return out;
        }

        pub fn same(comptime id: u32, comptime name: []const u8) Entry {
            return .{ id, .{ .name = name, .class = .identical, .action = .pass } };
        }

        pub fn drop(comptime id: u32, comptime name: []const u8, comptime note: []const u8) Entry {
            return .{ id, .{ .name = name, .class = .unsupported, .action = .drop, .note = note } };
        }

        pub fn edit(comptime id: u32, comptime name: []const u8, comptime class: Class, comptime body: fn (*Ctx, wire.Pipe) Error!void) Entry {
            return .{ id, .{ .name = name, .class = class, .action = .{ .rewrite = .{ .body = body } } } };
        }

        pub fn custom(comptime id: u32, comptime name: []const u8, comptime class: Class, comptime run: fn (*Ctx, *wire.Reader) Error!void) Entry {
            return .{ id, .{ .name = name, .class = class, .action = .{ .custom = run } } };
        }
    };
}
