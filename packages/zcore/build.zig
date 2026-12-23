const std = @import("std");

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.addModule("zcore", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const test_step = b.step("test", "Run tests");

    const mod_tests = b.addTest(.{
        .root_module = mod,
    });
    test_step.dependOn(&b.addRunArtifact(mod_tests).step);

    b.dependOnDirectoryContents(b.path("test"));

    const io = b.graph.io;
    var test_dir = try b.root.openDir(io, "test", .{ .iterate = true });
    defer test_dir.close(io);

    var walker = try test_dir.walk(b.allocator);
    defer walker.deinit();

    while (try walker.next(io)) |entry| {
        if (entry.kind == .directory) {
            b.dependOnDirectoryContents(b.path(b.fmt("test/{s}", .{entry.path})));
            continue;
        }
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".zig")) continue;

        const file_test = b.addTest(.{
            .name = entry.path,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("test/{s}", .{entry.path})),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "zcore", .module = mod },
                },
            }),
        });

        test_step.dependOn(&b.addRunArtifact(file_test).step);
    }
}
