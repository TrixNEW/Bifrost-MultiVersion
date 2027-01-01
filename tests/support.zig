const std = @import("std");
const abi = @import("bifrost_plugin").abi;

/// Stands in for the host: keeps what a translation commits.
pub const Sink = struct {
    scratch: []u8,
    reserved: usize = 0,
    store: std.ArrayList(u8) = .empty,
    packets: std.ArrayList(Packet) = .empty,
    allocator: std.mem.Allocator,
    /// Commits refused from here on, to test a full budget
    fail_after: usize = std.math.maxInt(usize),

    pub const Packet = struct { target: abi.PacketTarget, start: usize, len: usize };

    pub fn init(allocator: std.mem.Allocator, capacity: usize) !Sink {
        return .{ .scratch = try allocator.alloc(u8, capacity), .allocator = allocator };
    }

    pub fn deinit(self: *Sink) void {
        self.allocator.free(self.scratch);
        self.store.deinit(self.allocator);
        self.packets.deinit(self.allocator);
    }

    pub fn reset(self: *Sink) void {
        self.store.clearRetainingCapacity();
        self.packets.clearRetainingCapacity();
        self.reserved = 0;
    }

    pub fn abiSink(self: *Sink) abi.PacketSink {
        return .{ .context = self, .reserve = reserve, .commit = commit };
    }

    pub fn bytes(self: *const Sink, index: usize) []const u8 {
        const packet = self.packets.items[index];
        return self.store.items[packet.start..][0..packet.len];
    }

    fn reserve(context: *anyopaque, capacity: usize) callconv(.c) ?[*]u8 {
        const self: *Sink = @ptrCast(@alignCast(context));
        if (capacity > self.scratch.len or self.packets.items.len >= self.fail_after) return null;
        self.reserved = capacity;
        // Anything a translation leaves unwritten must not look like data
        @memset(self.scratch[0..capacity], 0xaa);
        return self.scratch.ptr;
    }

    fn commit(context: *anyopaque, target: abi.PacketTarget, len: usize) callconv(.c) abi.Status {
        const self: *Sink = @ptrCast(@alignCast(context));
        if (len > self.reserved) return .invalid_argument;
        const start = self.store.items.len;
        self.store.appendSlice(self.allocator, self.scratch[0..len]) catch return .failed;
        self.packets.append(self.allocator, .{ .target = target, .start = start, .len = len }) catch return .failed;
        self.reserved = 0;
        return .ok;
    }
};
