//! Minecraft 1.16.100, protocol 419.
const std = @import("std");
const abi = @import("bifrost_plugin").abi;
const translate = @import("../translate.zig");

pub const protocol: u32 = 419;
pub const minecraft_version = "1.16.100";
pub const raknet_version: u32 = 10;
pub const flags: abi.ProtocolFlags = .{ .login_first = true, .legacy_chain = true, .cfb8 = true, .fixed_pack_response = true };

/// What every session of this version shares. Read-only once the plugin is up.
pub const Shared = struct {
    policy: translate.Policy = .drop,
};

/// What one client's connection has said so far.
pub const Session = struct {
    shared: *const Shared,

    pub fn init(shared: *const Shared) Session {
        return .{ .shared = shared };
    }
};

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
}
