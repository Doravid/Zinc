const std = @import("std");
const linux = std.os.linux;
const xdg: type = @import("zcore").XDG;

// GET ENV TESTS
// *******************************************************************
test "null xdg.getEnv" {
    const env: [2][]const u8 = .{ "USER=fern", "SHELL=/bin/zsh" };
    const emptyEnv: [0][]const u8 = .{};
    const res1 = xdg.getEnv(&env, "HOME");
    const res2 = xdg.getEnv(&emptyEnv, "HOME");
    try std.testing.expectEqual(res1, null);
    try std.testing.expectEqual(res2, null);
}
test "simple xdg.getEnv" {
    const envWithHome: [3][]const u8 = .{ "USER=fern", "HOME=/home/fern", "TERM=fish" };

    const res1 = xdg.getEnv(&envWithHome, "HOME");
    const res2 = xdg.getEnv(&envWithHome, "USER");
    const res3 = xdg.getEnv(&envWithHome, "TERM");

    try std.testing.expectEqualStrings(res1.?, "/home/fern");
    try std.testing.expectEqualStrings(res2.?, "fern");
    try std.testing.expectEqualStrings(res3.?, "fish");
}
test "previxCollision xdg.getEnv" {
    const keyPrefixCollisionEnv: [3][]const u8 = .{ "HOMEPAGE=/var/www", "HOM=/tmp", "HOME=/home/fern" };

    // Check previx collisons work
    const res1 = xdg.getEnv(&keyPrefixCollisionEnv, "HOME");
    const res2 = xdg.getEnv(&keyPrefixCollisionEnv, "HOM");
    const res3 = xdg.getEnv(&keyPrefixCollisionEnv, "HOME=/home");

    try std.testing.expectEqualStrings(res1.?, "/home/fern");
    try std.testing.expectEqualStrings(res2.?, "/tmp");
    try std.testing.expectEqual(res3, null);
}
test "has= xdg.getEnv" {
    const hasEqualEnv: [1][]const u8 = .{"FLAGS=--theme=dark=1"};

    const res = xdg.getEnv(&hasEqualEnv, "FLAGS");
    try std.testing.expectEqualStrings(res.?, "--theme=dark=1");
}
test "no value xdg.getEnv" {
    const emptyAfterEqualEnv: [1][]const u8 = .{"XDG_DATA_HOME="};
    const res = xdg.getEnv(&emptyAfterEqualEnv, "XDG_DATA_HOME");
    try std.testing.expectEqualStrings(res.?, "");
}
test "malformed xdg.getEnv" {
    const malformedEnv: [2][]const u8 = .{ "BROKEN_ENTRY", "HOME=/home/fern" };
    const res1 = xdg.getEnv(&malformedEnv, "BROKEN_ENTRY");
    const res2 = xdg.getEnv(&malformedEnv, "HOME");
    try std.testing.expectEqual(res1, null);
    try std.testing.expectEqualStrings(res2.?, "/home/fern");
}
test "duplicate xdg.getEnv" {
    const duplicateEnv: [2][]const u8 = .{ "HOME=/home/first", "HOME=/home/second" };

    const res = xdg.getEnv(&duplicateEnv, "HOME");
    try std.testing.expectEqualStrings(res.?, "/home/first");
}

// normalizeAbsPath tests
// *******************************************************************

test "reject empty normalizeAbsPath" {
    const nullVal = xdg.normalizeAbsPath("");
    try std.testing.expectEqual(null, nullVal);
}

test "Relative paths / unexpanded tildes are rejected" {
    const config = xdg.normalizeAbsPath("config");
    const cache = xdg.normalizeAbsPath("./cache");
    const share = xdg.normalizeAbsPath("../share");
    const tildeConfig = xdg.normalizeAbsPath("~/.config");

    try std.testing.expectEqual(null, config);

    try std.testing.expectEqual(null, cache);

    try std.testing.expectEqual(null, share);

    try std.testing.expectEqual(null, tildeConfig);
}

test "clean unchanged norm abs path" {
    const slash = xdg.normalizeAbsPath("/home/fern/.local/share");
    try std.testing.expectEqualStrings("/home/fern/.local/share", slash.?);
}
test "trailing stripped / norm abs path" {
    const slash = xdg.normalizeAbsPath("/home/fern/");
    try std.testing.expectEqualStrings("/home/fern", slash.?);
}

test "single and multi / norm abs path" {
    const slash = xdg.normalizeAbsPath("/");
    const slashes = xdg.normalizeAbsPath("////");
    try std.testing.expectEqualStrings("/", slash.?);
    try std.testing.expectEqualStrings("/", slashes.?);
}

// dataHome tests
// *******************************************************************

test "valid XDG_DATA_HOME overrides home dataHome" {
    const allocator = std.testing.allocator;
    const env: [2][]const u8 = .{ "HOME=/home/fern", "XDG_DATA_HOME=/opt/zinc/data//" };
    const res = try xdg.dataHome(allocator, &env);
    try std.testing.expectEqualStrings("/opt/zinc/data", res);
    allocator.free(res);
}
test "invalid XDG_DATA_HOME and / home dataHome" {
    const allocator = std.testing.allocator;
    const env: [1][]const u8 = .{"HOME=/"};
    const env2: [1][]const u8 = .{"HOME=/////"};

    const res = try xdg.dataHome(allocator, &env);
    const res2 = try xdg.dataHome(allocator, &env2);
    try std.testing.expectEqualStrings("/.local/share", res);
    try std.testing.expectEqualStrings("/.local/share", res2);
    allocator.free(res);
    allocator.free(res2);
}
test "invalid XDG_DATA_HOMEs home dataHome" {
    const allocator = std.testing.allocator;
    const env1: [2][]const u8 = .{ "HOME=/home/fern", "XDG_DATA_HOME=" };
    const env2: [2][]const u8 = .{ "HOME=/home/fern", "XDG_DATA_HOME=local/share" };
    const env3: [2][]const u8 = .{ "HOME=/home/fern", "XDG_DATA_HOME=~/.local/share" };
    const res1 = try xdg.dataHome(allocator, &env1);
    const res2 = try xdg.dataHome(allocator, &env2);
    const res3 = try xdg.dataHome(allocator, &env3);

    try std.testing.expectEqualStrings("/home/fern/.local/share", res1);
    try std.testing.expectEqualStrings("/home/fern/.local/share", res2);
    try std.testing.expectEqualStrings("/home/fern/.local/share", res3);
    allocator.free(res1);
    allocator.free(res2);
    allocator.free(res3);
}
test "missing or borked home dataHome" {
    const allocator = std.testing.allocator;
    const env1: [2][]const u8 = .{ "HOME=home/fern", "XDG_DATA_HOME=/var/data" };
    const env2: [1][]const u8 = .{"HOME=home/fern"};
    const env3: [1][]const u8 = .{"HOME="};
    const env4: [1][]const u8 = .{"OK=BOOMER"};

    const res1 = try xdg.dataHome(allocator, &env1);
    const res2 = xdg.dataHome(allocator, &env2);
    const res3 = xdg.dataHome(allocator, &env3);
    const res4 = xdg.dataHome(allocator, &env4);

    try std.testing.expectEqualStrings("/var/data", res1);
    try std.testing.expectError(error.InvalidHome, res2);
    try std.testing.expectError(error.InvalidHome, res3);
    try std.testing.expectError(error.InvalidHome, res4);
    allocator.free(res1);
}
test "Failing allocator should cause an error home dataHome" {
    const allocator = std.testing.failing_allocator;
    const env1: [2][]const u8 = .{ "HOME=/home/fern", "XDG_DATA_HOME=/var/data" };
    const env2: [1][]const u8 = .{"HOME=/home/fern"};

    const res1 = xdg.dataHome(allocator, &env1);
    const res2 = xdg.dataHome(allocator, &env2);

    try std.testing.expectError(error.OutOfMemory, res1);
    try std.testing.expectError(error.OutOfMemory, res2);
}
