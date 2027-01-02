const std = @import("std");
const abi = @import("bifrost_plugin").abi;
const wire = @import("multiversion").wire;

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

/// One input of a fixture file and what the reference made of it.
pub const Record = struct {
    id: u32,
    seed: u32,
    input: []const u8,
    /// Null where the reference itself failed on the input
    outputs: ?[]const []const u8,
};

/// Reads the records tools/oracle/fix wrote.
pub const Fixture = struct {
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

    pub fn next(self: *Fixture) ?Record {
        if (self.pos >= self.data.len) return null;
        var record: Record = .{ .id = self.word(), .seed = self.word(), .input = self.blob(), .outputs = null };
        const count = self.word();
        if (count == std.math.maxInt(u32)) return record;
        for (self.outputs[0..count]) |*out| out.* = self.blob();
        record.outputs = self.outputs[0..count];
        return record;
    }
};

/// Puts together a chunk in the native form.
pub const ChunkBuilder = struct {
    /// Where in a section, and which palette entry
    pub const Cell = struct { u32, u32 };

    list: std.ArrayList(u8) = .empty,
    gpa: std.mem.Allocator,

    pub fn deinit(self: *ChunkBuilder) void {
        self.list.deinit(self.gpa);
    }

    pub fn bytes(self: *ChunkBuilder, data: []const u8) !void {
        try self.list.appendSlice(self.gpa, data);
    }

    pub fn byte(self: *ChunkBuilder, value: u8) !void {
        try self.list.append(self.gpa, value);
    }

    pub fn vi32(self: *ChunkBuilder, value: i32) !void {
        var buf: [5]u8 = undefined;
        var w: wire.Writer = .init(&buf);
        try w.vi32(value);
        try self.bytes(w.written());
    }

    pub fn vu32(self: *ChunkBuilder, value: u32) !void {
        var buf: [5]u8 = undefined;
        var w: wire.Writer = .init(&buf);
        try w.vu32(value);
        try self.bytes(w.written());
    }

    /// A storage where every cell holds the same value.
    pub fn uniform(self: *ChunkBuilder, value: i32) !void {
        try self.byte(1);
        try self.vi32(value);
    }

    /// A storage of `bits` wide indices into `palette`, all zero but `set`.
    pub fn paletted(self: *ChunkBuilder, bits: u5, palette: []const i32, set: []const Cell) !void {
        const per_word = 32 / @as(u32, bits);
        const words = try self.gpa.alloc(u32, (4096 + per_word - 1) / per_word);
        defer self.gpa.free(words);
        @memset(words, 0);
        for (set) |entry| words[entry[0] / per_word] |= entry[1] << @intCast(entry[0] % per_word * bits);
        try self.byte(@as(u8, bits) << 1 | 1);
        for (words) |word| try self.bytes(&std.mem.toBytes(std.mem.nativeToLittle(u32, word)));
        try self.vi32(@intCast(palette.len));
        for (palette) |value| try self.vi32(value);
    }
};
