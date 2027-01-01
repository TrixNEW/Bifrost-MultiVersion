//! Minecraft 1.16.100, protocol 419.
const std = @import("std");
const abi = @import("bifrost_plugin").abi;
const translate = @import("../translate.zig");
pub const tables = @import("tables.zig");
pub const item = @import("item.zig");

pub const protocol: u32 = 419;
pub const minecraft_version = "1.16.100";
pub const raknet_version: u32 = 10;
pub const flags: abi.ProtocolFlags = .{ .login_first = true, .legacy_chain = true, .cfb8 = true, .fixed_pack_response = true };

/// What every session of this version shares. Read-only once the plugin is up.
pub const Shared = struct {
    policy: translate.Policy = .drop,
    /// Whether block entities reach the client as the backend sent them,
    /// rather than without the items they hold
    raw_block_entities: bool = false,
};

/// What one client's connection has said so far.
pub const Session = struct {
    shared: *const Shared,
    /// How the backend numbers block states
    blocks: BlockSpace = .sequential,
    /// How many blocks of its own the backend registered
    custom_blocks: u32 = 0,
    /// Whether the backend numbers items as the tables do. Where it does not,
    /// no item can be told from another, and none is shown or accepted.
    items_stock: bool = true,
    /// Whether the backend wants block breaking reported inside the input
    /// packet, as native clients do, rather than as actions of their own
    input_carries_breaking: bool = false,
    /// What the client did since its last input packet that a native client
    /// reports inside that packet
    pending: Pending = .{},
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
        const stock = self.blocks.toStock(id) orelse return tables.blocks.old_air;
        return tables.blocks.toOld(stock) orelse tables.blocks.old_air;
    }

    /// The backend's runtime ID for a 1.16.100 one.
    pub fn blockToNative(self: *const Session, old: u32) ?u32 {
        return self.blocks.fromStock(tables.blocks.toNative(old) orelse return null);
    }

    pub fn itemToOld(self: *const Session, id: i32, meta: u32, block: i32) ?tables.items.Old {
        if (!self.items_stock) return null;
        if (block > 0) return tables.items.blockToOld(self.blocks.toStock(@intCast(block)) orelse return null);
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
    pub const max_breaking = 8;
    pub const Breaking = struct { action: i32, x: i32, y: i32, z: i32, face: i32 };
};

/// How a backend's block runtime IDs relate to the stock ones the tables use.
pub const BlockSpace = union(enum) {
    /// Stock states in their usual order
    sequential,
    /// Network hashes of the states
    hashed,

    pub fn toStock(self: BlockSpace, id: u32) ?u32 {
        return switch (self) {
            .sequential => if (id < tables.blocks.native_count) id else null,
            .hashed => tables.blocks.byHash(id),
        };
    }

    pub fn fromStock(self: BlockSpace, stock: u32) u32 {
        return switch (self) {
            .sequential => stock,
            .hashed => tables.blocks.hash(stock),
        };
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
    _ = tables;
    _ = item;
    _ = @import("../nbt.zig");
}
