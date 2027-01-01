const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const filters = b.option([]const []const u8, "test-filter", "Only run tests whose name contains this") orelse &.{};
    const only = b.option(u32, "only", "Show differential details for this packet ID") orelse std.math.maxInt(u32);

    const sdk = b.createModule(.{ .root_source_file = b.path("vendor/bifrost/sdk.zig") });
    const core = b.addModule("multiversion", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "bifrost_plugin", .module = sdk }},
    });

    const entry = b.createModule(.{
        .root_source_file = b.path("src/plugin.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "bifrost_plugin", .module = sdk },
            .{ .name = "multiversion", .module = core },
        },
    });
    entry.addAnonymousImport("plugin.toml", .{ .root_source_file = b.path("plugin.toml") });
    const plugin = b.addLibrary(.{ .name = "MultiVersion", .linkage = .dynamic, .root_module = entry });
    const file = b.fmt("MultiVersion{s}", .{target.result.dynamicLibSuffix()});
    b.getInstallStep().dependOn(&b.addInstallFileWithDir(plugin.getEmittedBin(), .{ .custom = "plugins" }, file).step);

    b.addNamedLazyPath("plugin", plugin.getEmittedBin());

    const options = b.addOptions();
    options.addOption(u32, "only", only);
    options.addOption(usize, "fuzz_rounds", b.option(usize, "fuzz-rounds", "Changed copies of each fixture to try") orelse 16);
    options.addOption([]const u8, "fixtures", b.root.joinString(b.allocator, "fixtures") catch @panic("out of memory"));
    options.addOption([]const u8, "sample_config", b.root.joinString(b.allocator, "MultiVersion.toml") catch @panic("out of memory"));

    const unit = b.addTest(.{ .root_module = core, .filters = filters });
    const suite = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "bifrost_plugin", .module = sdk },
            .{ .name = "multiversion", .module = core },
            .{ .name = "plugin", .module = entry },
            .{ .name = "options", .module = options.createModule() },
        },
    }), .filters = filters });
    const test_step = b.step("test", "Run every test");
    test_step.dependOn(&b.addRunArtifact(unit).step);
    test_step.dependOn(&b.addRunArtifact(suite).step);

    const matrix = b.addExecutable(.{ .name = "matrix", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/matrix.zig"),
        .target = b.graph.host,
        .imports = &.{.{ .name = "multiversion", .module = core }},
    }) });
    const write_matrix = b.addRunArtifact(matrix);
    write_matrix.addArg("docs/matrix.json");
    b.step("matrix", "Write the compatibility matrix to docs/matrix.json").dependOn(&write_matrix.step);

    const bench = b.addExecutable(.{ .name = "bench", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/bench.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "bifrost_plugin", .module = sdk },
            .{ .name = "multiversion", .module = core },
            .{ .name = "options", .module = options.createModule() },
            .{ .name = "support", .module = b.createModule(.{
                .root_source_file = b.path("tests/support.zig"),
                .imports = &.{
                    .{ .name = "bifrost_plugin", .module = sdk },
                    .{ .name = "multiversion", .module = core },
                },
            }) },
        },
    }) });
    const run_bench = b.addRunArtifact(bench);
    run_bench.addPassthruArgs();
    b.step("bench", "Measure translation cost per packet").dependOn(&run_bench.step);
}
