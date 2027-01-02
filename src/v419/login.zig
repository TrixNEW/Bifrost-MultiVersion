//! The client's own description of itself, which the backend gets with the
//! login. Current servers refuse one without the fields added since 1.16.100.
const std = @import("std");
const json = @import("../json.zig");

/// Fields PocketMine insists on that 1.16.100 does not send, at the value
/// that says the least.
const added = [_][2][]const u8{
    .{ "ClientEditorConnectionIntent", "0" },
    .{ "ClientIsEditorCapable", "false" },
    .{ "CompatibleWithClientSideChunkGen", "false" },
    .{ "FilterProfanity", "false" },
    .{ "GraphicsMode", "0" },
    .{ "MaxViewDistance", "0" },
    .{ "MemoryTier", "0" },
    .{ "PlatformType", "0" },
    .{ "SkinGeometryDataEngineVersion", "\"\"" },
    .{ "TrustedSkin", "false" },
};

/// The same document with the fields it lacks at its end. The caller frees it.
pub fn complete(allocator: std.mem.Allocator, text: []const u8) (json.Error || error{OutOfMemory})![]u8 {
    const object = try json.document(text);
    if (json.kind(object) != .object) return error.Invalid;
    var present: [added.len]bool = @splat(false);
    var empty = true;
    var walk: json.Walker = .init(object);
    while (walk.next()) |member| {
        empty = false;
        for (added, &present) |field, *seen| {
            if (json.is(member.key, field[0])) seen.* = true;
        }
    }
    const room = comptime blk: {
        var sum: usize = 0;
        for (added) |field| sum += field[0].len + field[1].len + ",\"\":".len;
        break :blk sum;
    };
    var out: std.ArrayList(u8) = try .initCapacity(allocator, object.len + room);
    errdefer out.deinit(allocator);
    out.appendSliceAssumeCapacity(object[0 .. object.len - 1]);
    for (added, present) |field, seen| {
        if (seen) continue;
        if (!empty) out.appendAssumeCapacity(',');
        empty = false;
        out.appendAssumeCapacity('"');
        out.appendSliceAssumeCapacity(field[0]);
        out.appendSliceAssumeCapacity("\":");
        out.appendSliceAssumeCapacity(field[1]);
    }
    out.appendAssumeCapacity('}');
    return out.toOwnedSlice(allocator);
}

test "a login gains the fields current servers insist on, and keeps its own" {
    const gpa = std.testing.allocator;
    for ([_][]const u8{ "{}", " {\"SkinId\":\"a\\\"}\", \"MemoryTier\" : 3, \"Trusted\\u0053kin\":true }\n" }) |text| {
        const whole = try complete(gpa, text);
        defer gpa.free(whole);
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, whole, .{ .duplicate_field_behavior = .@"error" });
        defer parsed.deinit();
        const object = parsed.value.object;
        for (added) |field| try std.testing.expect(object.contains(field[0]));
        if (object.get("SkinId")) |id| {
            try std.testing.expectEqualStrings("a\"}", id.string);
            try std.testing.expectEqual(@as(i64, 3), object.get("MemoryTier").?.integer);
            try std.testing.expect(object.get("TrustedSkin").?.bool);
        } else try std.testing.expectEqual(added.len, object.count());
    }
    try std.testing.expectError(error.Invalid, complete(gpa, "[]"));
    try std.testing.expectError(error.Invalid, complete(gpa, "{\"a\":"));
}
