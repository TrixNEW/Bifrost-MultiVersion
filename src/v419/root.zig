//! Minecraft 1.16.100, protocol 419.
const std = @import("std");
const abi = @import("bifrost_plugin").abi;
const translate = @import("../translate.zig");
pub const tables = @import("tables.zig");
pub const item = @import("item.zig");
pub const Palette = @import("palette.zig").Palette;
pub const standIn = @import("palette.zig").standIn;
pub const completeClientData = @import("login.zig").complete;

pub const protocol: u32 = 419;
pub const minecraft_version = "1.16.100";
pub const raknet_version: u32 = 10;
pub const flags: abi.ProtocolFlags = .{ .login_first = true, .legacy_chain = true, .cfb8 = true, .fixed_pack_response = true };

/// What every session of this version shares. Read-only once the plugin is up.
pub const Shared = struct {
    policy: translate.Policy = .drop,
    /// What one of the backend's own blocks looks like to the client
    custom_block: u16 = tables.blocks.old_air,
    /// Whether block entities reach the client as the backend sent them,
    /// rather than without the items they hold
    raw_block_entities: bool = false,
};

/// What one client's connection has said so far.
pub const Session = struct {
    shared: *const Shared,
    /// How the backend numbers block states
    blocks: Palette = .{},
    /// Whether the backend numbers items as the tables do. Where it does not,
    /// no item can be told from another, and none is shown or accepted.
    items_stock: bool = true,
    /// Whether the backend wants block breaking reported inside the input
    /// packet, as native clients do, rather than as actions of their own
    input_carries_breaking: bool = false,
    /// What the client did since its last input packet that a native client
    /// reports inside that packet
    pending: Pending = .{},
    /// The player's unique ID, and whether they were last said to be flying,
    /// by themselves or by the backend
    own_id: i64 = 0,
    flying: bool = false,
    /// The container the backend last opened, which a native client names
    /// again when it closes it
    window: u8 = 0,
    window_kind: u8 = 0,

    pub fn init(shared: *const Shared) Session {
        return .{ .shared = shared };
    }

    /// The 1.16.100 runtime ID for one of the backend's, and whether it is a
    /// stand-in for a block 1.16.100 cannot show.
    pub fn blockToOld(self: *const Session, id: u32) u16 {
        const stock = self.blocks.toStock(id) orelse return self.shared.custom_block;
        return tables.blocks.toOld(stock) orelse tables.blocks.old_air;
    }

    /// The backend's runtime ID for a 1.16.100 one.
    pub fn blockToNative(self: *const Session, old: u32) ?u32 {
        return self.blocks.fromStock(tables.blocks.toNative(old) orelse return null);
    }

    pub fn itemToOld(self: *const Session, id: i32, meta: u32, block: i32) ?tables.items.Old {
        if (!self.items_stock) return null;
        // A hashed block ID may have its top bit set
        if (block != 0) return tables.items.blockToOld(self.blocks.toStock(@bitCast(block)) orelse return null);
        return tables.items.toOld(id, meta);
    }

    pub fn itemToNative(self: *const Session, id: i32, meta: u32) ?tables.items.Native {
        if (!self.items_stock) return null;
        var native = tables.items.toNative(id, meta) orelse return null;
        if (native.block != 0) native.block = self.blocks.fromStock(native.block);
        return native;
    }
};

/// Actions waiting for the client's next input packet.
pub const Pending = struct {
    /// Input flags, by their native numbers
    flags: u64 = 0,
    breaking: [max_breaking]Breaking = undefined,
    breaking_len: u8 = 0,

    /// More than a client produces between two inputs, which come every tick
    pub const max_breaking = 16;

    pub const start_flying: u64 = 1 << 42;
    pub const stop_flying: u64 = 1 << 43;
    pub const flight_flags = start_flying | stop_flying;
    pub const Breaking = struct { action: i32, x: i32, y: i32, z: i32, face: i32 };

    /// Keeps a step of breaking a block. A client cannot take this many in one
    /// tick; the rest would only make the input packet grow without bound.
    pub fn addBreaking(self: *Pending, step: Breaking) void {
        if (self.breaking_len == self.breaking.len) return;
        self.breaking[self.breaking_len] = step;
        self.breaking_len += 1;
    }
};

pub const Direction = translate.Direction;
pub const R = translate.Rules(Session);
pub const rules = @import("rules.zig");

/// One native packet from the backend, on its way to the client.
pub fn fromBackend(session: *Session, stats: *translate.Stats, bytes: []const u8, sink: *const abi.PacketSink) translate.Result {
    return R.apply(&rules.clientbound, session, stats, .clientbound, session.shared.policy, bytes, sink);
}

/// One 1.16.100 packet from the client, on its way to the backend.
pub fn fromPlayer(session: *Session, stats: *translate.Stats, bytes: []const u8, sink: *const abi.PacketSink) translate.Result {
    return R.apply(&rules.serverbound, session, stats, .serverbound, session.shared.policy, bytes, sink);
}

test {
    _ = rules;
    _ = @import("clientbound.zig");
    _ = tables;
    _ = item;
    _ = @import("login.zig");
    _ = @import("../nbt.zig");
    _ = @import("palette.zig");
}

test "block items keep their block when it travels as a hash" {
    const shared: Shared = .{};
    var session: Session = .init(&shared);
    session.blocks.hashed = true;
    var high: u32 = 0;
    for (0..tables.blocks.native_count) |index| {
        const stock: u32 = @intCast(index);
        const hash: i32 = @bitCast(tables.blocks.hash(stock));
        if (hash < 0) high += 1;
        try std.testing.expectEqual(tables.items.blockToOld(stock), session.itemToOld(1, 0, hash));
    }
    try std.testing.expect(high > 1000);
}
