const std = @import("std");
const linux = std.os.linux;
const xdg: type = @import("zcore").XDG;

// GET ENV TESTS
// *******************************************************************
test "null xdg.getEnv" {
    const env: [2][]const u8 = .{ "USER=fern", "SHELL=/bin/zsh" };
    const emptyEnv: [0][]const u8 = .{};
    const res1 = xdg.test_getEnv(&env, "HOME");
    const res2 = xdg.test_getEnv(&emptyEnv, "HOME");
    try std.testing.expectEqual(res1, null);
    try std.testing.expectEqual(res2, null);
}
test "simple xdg.getEnv" {
    const envWithHome: [3][]const u8 = .{ "USER=fern", "HOME=/home/fern", "TERM=fish" };

    const res1 = xdg.test_getEnv(&envWithHome, "HOME");
    const res2 = xdg.test_getEnv(&envWithHome, "USER");
    const res3 = xdg.test_getEnv(&envWithHome, "TERM");

    try std.testing.expectEqualStrings(res1.?, "/home/fern");
    try std.testing.expectEqualStrings(res2.?, "fern");
    try std.testing.expectEqualStrings(res3.?, "fish");
}
test "previxCollision xdg.getEnv" {
    const keyPrefixCollisionEnv: [3][]const u8 = .{ "HOMEPAGE=/var/www", "HOM=/tmp", "HOME=/home/fern" };

    // Check previx collisons work
    const res1 = xdg.test_getEnv(&keyPrefixCollisionEnv, "HOME");
    const res2 = xdg.test_getEnv(&keyPrefixCollisionEnv, "HOM");
    const res3 = xdg.test_getEnv(&keyPrefixCollisionEnv, "HOME=/home");

    try std.testing.expectEqualStrings(res1.?, "/home/fern");
    try std.testing.expectEqualStrings(res2.?, "/tmp");
    try std.testing.expectEqual(res3, null);
}
test "has= xdg.getEnv" {
    const hasEqualEnv: [1][]const u8 = .{"FLAGS=--theme=dark=1"};

    const res = xdg.test_getEnv(&hasEqualEnv, "FLAGS");
    try std.testing.expectEqualStrings(res.?, "--theme=dark=1");
}
test "no value xdg.getEnv" {
    const emptyAfterEqualEnv: [1][]const u8 = .{"XDG_DATA_HOME="};
    const res = xdg.test_getEnv(&emptyAfterEqualEnv, "XDG_DATA_HOME");
    try std.testing.expectEqualStrings(res.?, "");
}
test "malformed xdg.getEnv" {
    const malformedEnv: [2][]const u8 = .{ "BROKEN_ENTRY", "HOME=/home/fern" };
    const res1 = xdg.test_getEnv(&malformedEnv, "BROKEN_ENTRY");
    const res2 = xdg.test_getEnv(&malformedEnv, "HOME");
    try std.testing.expectEqual(res1, null);
    try std.testing.expectEqualStrings(res2.?, "/home/fern");
}
test "duplicate xdg.getEnv" {
    const duplicateEnv: [2][]const u8 = .{ "HOME=/home/first", "HOME=/home/second" };

    const res = xdg.test_getEnv(&duplicateEnv, "HOME");
    try std.testing.expectEqualStrings(res.?, "/home/first");
}

// normalizeAbsPath tests
// *******************************************************************

test "reject empty normalizeAbsPath" {
    const nullVal = xdg.test_normalizeAbsPath("");
    try std.testing.expectEqual(null, nullVal);
}

test "Relative paths / unexpanded tildes are rejected" {
    const config = xdg.test_normalizeAbsPath("config");
    const cache = xdg.test_normalizeAbsPath("./cache");
    const share = xdg.test_normalizeAbsPath("../share");
    const tildeConfig = xdg.test_normalizeAbsPath("~/.config");

    try std.testing.expectEqual(null, config);

    try std.testing.expectEqual(null, cache);

    try std.testing.expectEqual(null, share);

    try std.testing.expectEqual(null, tildeConfig);
}

test "clean unchanged norm abs path" {
    const slash = xdg.test_normalizeAbsPath("/home/fern/.local/share");
    try std.testing.expectEqualStrings("/home/fern/.local/share", slash.?);
}
test "trailing stripped / norm abs path" {
    const slash = xdg.test_normalizeAbsPath("/home/fern/");
    try std.testing.expectEqualStrings("/home/fern", slash.?);
}

test "single and multi / norm abs path" {
    const slash = xdg.test_normalizeAbsPath("/");
    const slashes = xdg.test_normalizeAbsPath("////");
    try std.testing.expectEqualStrings("/", slash.?);
    try std.testing.expectEqualStrings("/", slashes.?);
}

// dataHome tests
// *******************************************************************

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

test "configHome stateHome and cacheHome default to HOME suffixes" {
    const allocator = std.testing.allocator;
    const env = [_][]const u8{"HOME=/home/fern"};

    const cfg = try xdg.configHome(allocator, &env);
    defer allocator.free(cfg);
    try std.testing.expectEqualStrings("/home/fern/.config", cfg);

    const state = try xdg.stateHome(allocator, &env);
    defer allocator.free(state);
    try std.testing.expectEqualStrings("/home/fern/.local/state", state);

    const cache = try xdg.cacheHome(allocator, &env);
    defer allocator.free(cache);
    try std.testing.expectEqualStrings("/home/fern/.cache", cache);
}

test "configHome stateHome and cacheHome respect explicit overrides without HOME" {
    const allocator = std.testing.allocator;
    const env = [_][]const u8{
        "XDG_CONFIG_HOME=/etc/zinc/",
        "XDG_STATE_HOME=/var/lib/zinc//",
        "XDG_CACHE_HOME=/var/cache/zinc",
    };

    const cfg = try xdg.configHome(allocator, &env);
    defer allocator.free(cfg);
    try std.testing.expectEqualStrings("/etc/zinc", cfg);

    const state = try xdg.stateHome(allocator, &env);
    defer allocator.free(state);
    try std.testing.expectEqualStrings("/var/lib/zinc", state);

    const cache = try xdg.cacheHome(allocator, &env);
    defer allocator.free(cache);
    try std.testing.expectEqualStrings("/var/cache/zinc", cache);
}

test "configHome stateHome and cacheHome ignore relative overrides independently" {
    const allocator = std.testing.allocator;
    const env = [_][]const u8{
        "HOME=/home/fern",
        "XDG_CONFIG_HOME=rel/cfg",
        "XDG_STATE_HOME=rel/state",
        "XDG_CACHE_HOME=rel/cache",
    };

    const cfg = try xdg.configHome(allocator, &env);
    defer allocator.free(cfg);
    try std.testing.expectEqualStrings("/home/fern/.config", cfg);

    const state = try xdg.stateHome(allocator, &env);
    defer allocator.free(state);
    try std.testing.expectEqualStrings("/home/fern/.local/state", state);

    const cache = try xdg.cacheHome(allocator, &env);
    defer allocator.free(cache);
    try std.testing.expectEqualStrings("/home/fern/.cache", cache);
}

// Test the parese path list
// *******************************

test "empty input returns an empty slice" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const res = try xdg.parsePathList(arena.allocator(), "");

    try std.testing.expectEqual(res.len, 0);
}
test "Single valid path is normalized and owned" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const res = try xdg.parsePathList(arena.allocator(), "/usr/share//");

    try std.testing.expectEqual(res.len, 1);
    try std.testing.expectEqualStrings(res[0], "/usr/share");
}
test "Multiple colon-separated paths preserve priority order" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const res = try xdg.parsePathList(arena.allocator(), "/var/lib/flatpak/exports/share/:/usr/local/share:/usr/share///");

    try std.testing.expectEqual(res.len, 3);
    try std.testing.expectEqualStrings(res[0], "/var/lib/flatpak/exports/share");
    try std.testing.expectEqualStrings(res[1], "/usr/local/share");
    try std.testing.expectEqualStrings(res[2], "/usr/share");
}
test "Empty segments from leading, trailing, or consecutive colons are skipped" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const res = try xdg.parsePathList(arena.allocator(), "::/usr/local/share:::/usr/share:");
    const res2 = try xdg.parsePathList(arena.allocator(), ":::");

    try std.testing.expectEqual(res.len, 2);
    try std.testing.expectEqualStrings(res[0], "/usr/local/share");
    try std.testing.expectEqualStrings(res[1], "/usr/share");

    try std.testing.expectEqual(res2.len, 0);
}
test "Relative paths and unexpanded tildes are skipped without dropping valid neighbors" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const res = try xdg.parsePathList(arena.allocator(), "relative/dir:/opt/zinc/share:./local:~/.local/share:/usr/share");
    const res2 = try xdg.parsePathList(arena.allocator(), "only/relative:../paths");

    try std.testing.expectEqual(res.len, 2);
    try std.testing.expectEqualStrings(res[0], "/opt/zinc/share");
    try std.testing.expectEqualStrings(res[1], "/usr/share");

    try std.testing.expectEqual(res2.len, 0);
}
test "Duplicate paths collapse to their first occurrence after normalization" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const res = try xdg.parsePathList(arena.allocator(), "/usr/local/share:/usr/share/:/usr/local/share//:/usr/share:/opt/share");

    try std.testing.expectEqual(res.len, 3);
    try std.testing.expectEqualStrings(res[0], "/usr/local/share");
    try std.testing.expectEqualStrings(res[1], "/usr/share");
    try std.testing.expectEqualStrings(res[2], "/opt/share");
}
test "mid-parse dOutOfMemory rolls back partial allocations with zero leaks" {
    const input = "/first/path:/second/path:/third/path";
    for (0..4) |fail_index| {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
            .fail_index = fail_index,
        });
        try std.testing.expectError(
            error.OutOfMemory,
            xdg.parsePathList(failing.allocator(), input),
        );
    }
}

test "mid-parse OutOfMemory rolls back partial allocations with zero leaks" {
    const Runner = struct {
        fn run(allocator: std.mem.Allocator) !void {
            const paths = try xdg.parsePathList(allocator, "/first/path:/second/path:/third/path");
            defer {
                for (paths) |p| allocator.free(p);
                allocator.free(paths);
            }
            try std.testing.expectEqual(@as(usize, 3), paths.len);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Runner.run, .{});
}

// dataDirs
// *******************************

test "unset vars" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);

    const env: [1][]const u8 = .{"KEY=VALUE"};
    const dataDirsResult = try xdg.dataDirs(arena.allocator(), &env);
    const configDirsResult = try xdg.configDirs(arena.allocator(), &env);
    defer arena.deinit();

    try std.testing.expectEqual(2, dataDirsResult.len);
    try std.testing.expectEqualStrings("/usr/local/share", dataDirsResult[0]);
    try std.testing.expectEqualStrings("/usr/share", dataDirsResult[1]);

    try std.testing.expectEqual(1, configDirsResult.len);
    try std.testing.expectEqualStrings("/etc/xdg", configDirsResult[0]);
}
test "Colon-only values fall back to defaults" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);

    const env: [2][]const u8 = .{ "XDG_DATA_DIRS=:::", "XDG_CONFIG_DIRS=:::" };
    const dataDirsResult = try xdg.dataDirs(arena.allocator(), &env);
    const configDirsResult = try xdg.configDirs(arena.allocator(), &env);
    defer arena.deinit();

    try std.testing.expectEqual(2, dataDirsResult.len);
    try std.testing.expectEqualStrings("/usr/local/share", dataDirsResult[0]);
    try std.testing.expectEqualStrings("/usr/share", dataDirsResult[1]);

    try std.testing.expectEqual(1, configDirsResult.len);
    try std.testing.expectEqualStrings("/etc/xdg", configDirsResult[0]);
}
test "All-relative values fall back to defaults" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);

    const env: [2][]const u8 = .{ "XDG_DATA_DIRS=rel/one:./two:~/three", "XDG_CONFIG_DIRS=rel/one:./two:~/three" };
    const dataDirsResult = try xdg.dataDirs(arena.allocator(), &env);
    const configDirsResult = try xdg.configDirs(arena.allocator(), &env);
    defer arena.deinit();

    try std.testing.expectEqual(2, dataDirsResult.len);
    try std.testing.expectEqualStrings("/usr/local/share", dataDirsResult[0]);
    try std.testing.expectEqualStrings("/usr/share", dataDirsResult[1]);

    try std.testing.expectEqual(1, configDirsResult.len);
    try std.testing.expectEqualStrings("/etc/xdg", configDirsResult[0]);
}

test "Valid overrides replace defaults while filtering bad neighbors" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);

    const env: [2][]const u8 = .{ "XDG_DATA_DIRS=/var/lib/flatpak/share/:rel/bad:/usr/share//", "XDG_CONFIG_DIRS=/opt/zinc/etc:/etc/xdg/" };
    const dataDirsResult = try xdg.dataDirs(arena.allocator(), &env);
    const configDirsResult = try xdg.configDirs(arena.allocator(), &env);
    defer arena.deinit();

    try std.testing.expectEqual(2, dataDirsResult.len);
    try std.testing.expectEqualStrings("/var/lib/flatpak/share", dataDirsResult[0]);
    try std.testing.expectEqualStrings("/usr/share", dataDirsResult[1]);

    try std.testing.expectEqual(2, configDirsResult.len);
    try std.testing.expectEqualStrings("/opt/zinc/etc", configDirsResult[0]);
    try std.testing.expectEqualStrings("/etc/xdg", configDirsResult[1]);
}

test "configDirs allocation failures clean up on both override and fallback paths" {
    const cases: [2][]const []const u8 = .{
        &.{"XDG_CONFIG_DIRS=/a:/b"},
        &.{},
    };

    for (cases) |env| {
        for (0..4) |fail_index| {
            var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
                .fail_index = fail_index,
            });
            const alloc = failing.allocator();

            if (xdg.configDirs(alloc, env)) |paths| {
                defer {
                    for (paths) |p| alloc.free(p);
                    alloc.free(paths);
                }
                try std.testing.expect(!failing.has_induced_failure);
            } else |err| {
                try std.testing.expectEqual(error.OutOfMemory, err);
            }
        }
    }
}

// findConfigFile
// ********************************

test "Rejects malformed or traversal subpaths" {
    const allo = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allo);
    const arenaAllocator = arena.allocator();
    const env: [1][]const u8 = .{"KEY=HOME"};

    try std.testing.expectEqual(error.InvalidSubpath, xdg.findConfigFile(arenaAllocator, &env, ""));
    try std.testing.expectEqual(error.InvalidSubpath, xdg.findConfigFile(arenaAllocator, &env, "/zinc/rc"));
    try std.testing.expectEqual(error.InvalidSubpath, xdg.findConfigFile(arenaAllocator, &env, "zinc/rc/"));
    try std.testing.expectEqual(error.InvalidSubpath, xdg.findConfigFile(arenaAllocator, &env, "zinc//rc"));
    try std.testing.expectEqual(error.InvalidSubpath, xdg.findConfigFile(arenaAllocator, &env, "./rc"));
    try std.testing.expectEqual(error.InvalidSubpath, xdg.findConfigFile(arenaAllocator, &env, "zinc/../rc"));
    try std.testing.expectError(error.InvalidSubpath, xdg.findConfigFile(arenaAllocator, &env, "zinc/\x00rc"));
}

test "findConfigFile returns null when no base directory contains the file" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "home_config");
    try tmp.dir.createDirPath(io, "sys_config");

    var setup_arena = std.heap.ArenaAllocator.init(gpa);
    defer setup_arena.deinit();
    const arena = setup_arena.allocator();

    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const home_path = try std.Io.Dir.path.join(arena, &.{ root, "home_config" });
    const sys_path = try std.Io.Dir.path.join(arena, &.{ root, "sys_config" });
    const missing_path = try std.Io.Dir.path.join(arena, &.{ root, "missing_config" });

    const env: [2][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_CONFIG_HOME={s}", .{home_path}),
        try std.fmt.allocPrint(arena, "XDG_CONFIG_DIRS={s}:{s}", .{ missing_path, sys_path }),
    };

    const found = try xdg.findConfigFile(gpa, &env, "zinc/rc");
    try std.testing.expectEqual(@as(?[]u8, null), found);
}

test "Skips matching directory names and follows file symlinks" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "user_cfg/zinc/rc");
    try tmp.dir.createDirPath(io, "sys_low/zinc");
    try tmp.dir.writeFile(io, .{
        .sub_path = "real_rc",
        .data = "key=value\n",
    });

    var setup_arena = std.heap.ArenaAllocator.init(gpa);
    defer setup_arena.deinit();
    const arena = setup_arena.allocator();

    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const real_file = try std.Io.Dir.path.join(arena, &.{ root, "real_rc" });
    try tmp.dir.symLink(io, real_file, "sys_low/zinc/rc", .{});

    const user_cfg = try std.Io.Dir.path.join(arena, &.{ root, "user_cfg" });
    const sys_low = try std.Io.Dir.path.join(arena, &.{ root, "sys_low" });
    const expected = try std.Io.Dir.path.join(arena, &.{ sys_low, "zinc/rc" });

    const env: [2][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_CONFIG_HOME={s}", .{user_cfg}),
        try std.fmt.allocPrint(arena, "XDG_CONFIG_DIRS={s}", .{sys_low}),
    };

    const found = (try xdg.findConfigFile(gpa, &env, "zinc/rc")) orelse return error.TestUnexpectedResult;
    defer gpa.free(found);

    try std.testing.expectEqualStrings(expected, found);
}

test "Falls through to configDirs when HOME is missing" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "sys_cfg/zinc");
    try tmp.dir.writeFile(io, .{
        .sub_path = "sys_cfg/zinc/rc",
        .data = "key=value\n",
    });

    var setup_arena = std.heap.ArenaAllocator.init(gpa);
    defer setup_arena.deinit();
    const arena = setup_arena.allocator();

    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const sys_cfg = try std.Io.Dir.path.join(arena, &.{ root, "sys_cfg" });
    const expected = try std.Io.Dir.path.join(arena, &.{ sys_cfg, "zinc/rc" });

    const env: [1][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_CONFIG_DIRS={s}", .{sys_cfg}),
    };

    const found = (try xdg.findConfigFile(gpa, &env, "zinc/rc")) orelse return error.TestUnexpectedResult;
    defer gpa.free(found);

    try std.testing.expectEqualStrings(expected, found);
}

test "Mid-lookup OutOfMemory cleans up candidate buffers" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "user_cfg");
    try tmp.dir.createDirPath(io, "sys_first");
    try tmp.dir.createDirPath(io, "sys_second/zinc");
    try tmp.dir.writeFile(io, .{
        .sub_path = "sys_second/zinc/rc",
        .data = "key=value\n",
    });

    var setup_arena = std.heap.ArenaAllocator.init(gpa);
    defer setup_arena.deinit();
    const arena = setup_arena.allocator();

    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const user_cfg = try std.Io.Dir.path.join(arena, &.{ root, "user_cfg" });
    const sys_first = try std.Io.Dir.path.join(arena, &.{ root, "sys_first" });
    const sys_second = try std.Io.Dir.path.join(arena, &.{ root, "sys_second" });
    const expected = try std.Io.Dir.path.join(arena, &.{ sys_second, "zinc/rc" });

    const env: [2][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_CONFIG_HOME={s}", .{user_cfg}),
        try std.fmt.allocPrint(arena, "XDG_CONFIG_DIRS={s}:{s}", .{ sys_first, sys_second }),
    };

    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(gpa, .{
            .fail_index = fail_index,
        });
        const alloc = failing.allocator();

        if (xdg.findConfigFile(alloc, &env, "zinc/rc")) |maybe_path| {
            defer if (maybe_path) |p| alloc.free(p);
            try std.testing.expect(!failing.has_induced_failure);
            try std.testing.expect(fail_index > 0);
            const path = maybe_path orelse return error.TestUnexpectedResult;
            try std.testing.expectEqualStrings(expected, path);
            break;
        } else |err| {
            try std.testing.expectEqual(error.OutOfMemory, err);
        }
    }
}

// Data FIle Finder

test "Priority order across XDG_DATA_HOME and XDG_DATA_DIRS" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "user_data/applications");
    try tmp.dir.createDirPath(io, "sys_high/applications");
    try tmp.dir.createDirPath(io, "sys_low/applications");
    try tmp.dir.createDirPath(io, "decoy_cfg/applications");

    try tmp.dir.writeFile(io, .{
        .sub_path = "decoy_cfg/applications/term.desktop",
        .data = "[Desktop Entry]\n",
    });

    var setup_arena = std.heap.ArenaAllocator.init(gpa);
    defer setup_arena.deinit();
    const arena = setup_arena.allocator();

    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const user_data = try std.Io.Dir.path.join(arena, &.{ root, "user_data" });
    const sys_high = try std.Io.Dir.path.join(arena, &.{ root, "sys_high" });
    const sys_low = try std.Io.Dir.path.join(arena, &.{ root, "sys_low" });
    const decoy_cfg = try std.Io.Dir.path.join(arena, &.{ root, "decoy_cfg" });

    const expected_low = try std.Io.Dir.path.join(arena, &.{ sys_low, "applications/term.desktop" });
    const expected_high = try std.Io.Dir.path.join(arena, &.{ sys_high, "applications/term.desktop" });
    const expected_user = try std.Io.Dir.path.join(arena, &.{ user_data, "applications/term.desktop" });

    const env: [3][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_CONFIG_HOME={s}", .{decoy_cfg}),
        try std.fmt.allocPrint(arena, "XDG_DATA_HOME={s}", .{user_data}),
        try std.fmt.allocPrint(arena, "XDG_DATA_DIRS={s}:{s}", .{ sys_high, sys_low }),
    };

    try tmp.dir.writeFile(io, .{
        .sub_path = "sys_low/applications/term.desktop",
        .data = "[Desktop Entry]\n",
    });
    {
        const found = (try xdg.findDataFile(gpa, &env, "applications/term.desktop")) orelse return error.TestUnexpectedResult;
        defer gpa.free(found);
        try std.testing.expectEqualStrings(expected_low, found);
    }

    try tmp.dir.writeFile(io, .{
        .sub_path = "sys_high/applications/term.desktop",
        .data = "[Desktop Entry]\n",
    });
    {
        const found = (try xdg.findDataFile(gpa, &env, "applications/term.desktop")) orelse return error.TestUnexpectedResult;
        defer gpa.free(found);
        try std.testing.expectEqualStrings(expected_high, found);
    }

    try tmp.dir.writeFile(io, .{
        .sub_path = "user_data/applications/term.desktop",
        .data = "[Desktop Entry]\n",
    });
    {
        const found = (try xdg.findDataFile(gpa, &env, "applications/term.desktop")) orelse return error.TestUnexpectedResult;
        defer gpa.free(found);
        try std.testing.expectEqualStrings(expected_user, found);
    }
}

test "Falls through to XDG_DATA_DIRS when HOME and XDG_DATA_HOME are unset" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "sys_data/applications");
    try tmp.dir.writeFile(io, .{
        .sub_path = "sys_data/applications/term.desktop",
        .data = "[Desktop Entry]\n",
    });

    var setup_arena = std.heap.ArenaAllocator.init(gpa);
    defer setup_arena.deinit();
    const arena = setup_arena.allocator();

    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const sys_data = try std.Io.Dir.path.join(arena, &.{ root, "sys_data" });
    const expected = try std.Io.Dir.path.join(arena, &.{ sys_data, "applications/term.desktop" });

    const env: [1][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_DATA_DIRS={s}", .{sys_data}),
    };

    const found = (try xdg.findDataFile(gpa, &env, "applications/term.desktop")) orelse return error.TestUnexpectedResult;
    defer gpa.free(found);

    try std.testing.expectEqualStrings(expected, found);
}

test "Returns null when absent from all data directories" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "user_data");
    try tmp.dir.createDirPath(io, "sys_data");

    var setup_arena = std.heap.ArenaAllocator.init(gpa);
    defer setup_arena.deinit();
    const arena = setup_arena.allocator();

    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const user_data = try std.Io.Dir.path.join(arena, &.{ root, "user_data" });
    const sys_data = try std.Io.Dir.path.join(arena, &.{ root, "sys_data" });

    const env: [2][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_DATA_HOME={s}", .{user_data}),
        try std.fmt.allocPrint(arena, "XDG_DATA_DIRS={s}", .{sys_data}),
    };

    const found = try xdg.findDataFile(gpa, &env, "applications/missing.desktop");
    try std.testing.expectEqual(@as(?[]u8, null), found);
}

// runtime dir tests

test "Unset or empty XDG_RUNTIME_DIR fails without falling back to HOME" {
    const allocator = std.testing.allocator;
    const envA: [1][]const u8 = .{"HOME=home/fern"};
    const envB: [2][]const u8 = .{ "HOME=home/fern", "XDG_RUNTIME_DIR=" };
    const res1 = xdg.runtimeDir(allocator, &envA);
    const res2 = xdg.runtimeDir(allocator, &envB);
    try std.testing.expectError(xdg.RuntimeDirError.MissingRuntimeDir, res1);
    try std.testing.expectError(xdg.RuntimeDirError.MissingRuntimeDir, res2);
}

test "Relative paths and interior NUL bytes return error.InvalidRuntimeDir" {
    const allocator = std.testing.allocator;
    const envA: [2][]const u8 = .{ "HOME=home/fern", "XDG_RUNTIME_DIR=~/run" };
    const envB: [2][]const u8 = .{ "HOME=home/fern", "XDG_RUNTIME_DIR=run/user/1000" };
    const envC: [2][]const u8 = .{ "HOME=home/fern", "XDG_RUNTIME_DIR=/run/user\x00/1000" };

    const res1 = xdg.runtimeDir(allocator, &envA);
    const res2 = xdg.runtimeDir(allocator, &envB);
    const res3 = xdg.runtimeDir(allocator, &envC);

    try std.testing.expectError(xdg.RuntimeDirError.InvalidRuntimeDir, res1);
    try std.testing.expectError(xdg.RuntimeDirError.InvalidRuntimeDir, res2);
    try std.testing.expectError(xdg.RuntimeDirError.InvalidRuntimeDir, res3);
}

test "Nonexistent path on disk returns error.RuntimeDirNotFound" {
    const allocator = std.testing.allocator;
    var ar = std.heap.ArenaAllocator.init(allocator);
    const arena = ar.allocator();
    defer ar.deinit();
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{
        .sub_path = "term.desktop",
        .data = "[Desktop Entry]\n",
    });
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);

    const envA: [1][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_RUNTIME_DIR={s}/missing", .{root}),
    };
    const envB: [1][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_RUNTIME_DIR={s}/term.desktop/sub", .{root}),
    };

    const res1 = xdg.runtimeDir(allocator, &envA);
    const res2 = xdg.runtimeDir(allocator, &envB);

    try std.testing.expectError(xdg.RuntimeDirError.RuntimeDirNotFound, res1);
    try std.testing.expectError(xdg.RuntimeDirError.RuntimeDirNotFound, res2);
}

test "Regular files and symlinks return error.NotDirectory" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var setup_arena = std.heap.ArenaAllocator.init(gpa);
    defer setup_arena.deinit();
    const arena = setup_arena.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{
        .sub_path = "reg_file",
        .data = "",
    });
    try tmp.dir.createDirPath(io, "real_dir");

    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const reg_file_c = try std.fmt.allocPrintSentinel(arena, "{s}/reg_file", .{root}, 0);
    const real_dir_c = try std.fmt.allocPrintSentinel(arena, "{s}/real_dir", .{root}, 0);
    const link_dir = try std.fmt.allocPrint(arena, "{s}/link_dir", .{root});

    try std.testing.expectEqual(
        .SUCCESS,
        std.os.linux.errno(std.os.linux.fchmodat(std.os.linux.AT.FDCWD, reg_file_c.ptr, 0o700)),
    );
    try std.testing.expectEqual(
        .SUCCESS,
        std.os.linux.errno(std.os.linux.fchmodat(std.os.linux.AT.FDCWD, real_dir_c.ptr, 0o700)),
    );

    try tmp.dir.symLink(io, real_dir_c, "link_dir", .{});

    const env_file: [1][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_RUNTIME_DIR={s}", .{reg_file_c}),
    };
    const env_link: [1][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_RUNTIME_DIR={s}", .{link_dir}),
    };

    try std.testing.expectError(xdg.RuntimeDirError.NotDirectory, xdg.runtimeDir(gpa, &env_file));
    try std.testing.expectError(xdg.RuntimeDirError.NotDirectory, xdg.runtimeDir(gpa, &env_link));
}

test "Directory owned by a different UID returns error.InvalidOwnership" {
    if (std.os.linux.geteuid() == 0) return error.SkipZigTest;

    const env: [1][]const u8 = .{"XDG_RUNTIME_DIR=/etc"};
    try std.testing.expectError(
        xdg.RuntimeDirError.InvalidOwnership,
        xdg.runtimeDir(std.testing.allocator, &env),
    );
}

test "Permissions other than exact 0o700 return error.InvalidPermissions" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var setup_arena = std.heap.ArenaAllocator.init(gpa);
    defer setup_arena.deinit();
    const arena = setup_arena.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "rt_dir");

    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const rt_dir_c = try std.fmt.allocPrintSentinel(arena, "{s}/rt_dir", .{root}, 0);
    defer _ = std.os.linux.fchmodat(std.os.linux.AT.FDCWD, rt_dir_c.ptr, 0o700);

    const env: [1][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_RUNTIME_DIR={s}", .{rt_dir_c}),
    };

    const modes = [_]std.os.linux.mode_t{ 0o755, 0o750, 0o770, 0o500, 0o1700 };
    for (modes) |mode| {
        try std.testing.expectEqual(
            .SUCCESS,
            std.os.linux.errno(std.os.linux.fchmodat(std.os.linux.AT.FDCWD, rt_dir_c.ptr, mode)),
        );
        try std.testing.expectError(
            xdg.RuntimeDirError.InvalidPermissions,
            xdg.runtimeDir(gpa, &env),
        );
    }
}

test "Valid 0o700 directory trims trailing slashes and handles OutOfMemory cleanly" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var setup_arena = std.heap.ArenaAllocator.init(gpa);
    defer setup_arena.deinit();
    const arena = setup_arena.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "rt_dir");

    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const rt_dir_c = try std.fmt.allocPrintSentinel(arena, "{s}/rt_dir", .{root}, 0);

    try std.testing.expectEqual(
        .SUCCESS,
        std.os.linux.errno(std.os.linux.fchmodat(std.os.linux.AT.FDCWD, rt_dir_c.ptr, 0o700)),
    );

    const env: [1][]const u8 = .{
        try std.fmt.allocPrint(arena, "XDG_RUNTIME_DIR={s}///", .{rt_dir_c}),
    };

    {
        const resolved = try xdg.runtimeDir(gpa, &env);
        defer gpa.free(resolved);
        try std.testing.expectEqualStrings(rt_dir_c, resolved);
    }

    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(gpa, .{
            .fail_index = fail_index,
        });
        const alloc = failing.allocator();

        if (xdg.runtimeDir(alloc, &env)) |resolved| {
            defer alloc.free(resolved);
            try std.testing.expect(!failing.has_induced_failure);
            try std.testing.expect(fail_index > 0);
            try std.testing.expectEqualStrings(rt_dir_c, resolved);
            break;
        } else |err| {
            try std.testing.expectEqual(xdg.RuntimeDirError.OutOfMemory, err);
        }
    }
}
