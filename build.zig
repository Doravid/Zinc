const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const dep = b.dependency("zcore", .{
        .target = target,
        .optimize = optimize,
    });

    const test_step = b.step("test", "Run tests");
    if (dep.builder.top_level_steps.get("test")) |zcore_test| {
        test_step.dependOn(&zcore_test.step);
    }
}
