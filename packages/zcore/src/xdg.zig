const std = @import("std");
const linux = std.os.linux;

pub const test_getEnv = getEnv;
pub const test_normalizeAbsPath = normalizeAbsPath;

pub const RuntimeDirError = error{
    MissingRuntimeDir,
    InvalidRuntimeDir,
    RuntimeDirNotFound,
    AccessDenied,
    NotDirectory,
    InvalidOwnership,
    InvalidPermissions,
    OutOfMemory,
    Unexpected,
};

pub fn dataHome(allocator: std.mem.Allocator, env: []const []const u8) ![]u8 {
    return genericHome(allocator, env, "XDG_DATA_HOME", ".local/share");
}

pub fn configHome(allocator: std.mem.Allocator, env: []const []const u8) ![]u8 {
    return genericHome(allocator, env, "XDG_CONFIG_HOME", ".config");
}

pub fn stateHome(allocator: std.mem.Allocator, env: []const []const u8) ![]u8 {
    return genericHome(allocator, env, "XDG_STATE_HOME", ".local/state");
}

pub fn cacheHome(allocator: std.mem.Allocator, env: []const []const u8) ![]u8 {
    return genericHome(allocator, env, "XDG_CACHE_HOME", ".cache");
}
pub fn parsePathList(allocator: std.mem.Allocator, raw: []const u8) error{OutOfMemory}![][]u8 {
    if (raw.len == 0) return &.{};
    var iter = std.mem.tokenizeAny(u8, raw, ":");

    var seen: std.array_hash_map.String(void) = .empty;
    defer seen.deinit(allocator);

    var list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (list.items) |p| allocator.free(p);
        list.deinit(allocator);
    }

    while (iter.next()) |rawPath| {
        if (normalizeAbsPath(rawPath)) |cleanPath| {
            if (!seen.contains(cleanPath)) {
                const duped = try allocator.dupe(u8, cleanPath);
                errdefer allocator.free(duped);
                try seen.put(allocator, duped, {});
                try list.append(allocator, duped);
            }
        }
    }

    return try list.toOwnedSlice(allocator);
}

pub fn normalizeAbsPath(path: []const u8) ?[]const u8 {
    if (path.len == 0 or path[0] != '/' or std.mem.containsAtLeastScalar(u8, path, 0, 1)) return null;

    if (path[path.len - 1] == '/') {
        var ind = path.len - 1;
        while (path[ind] == '/') {
            if (ind > 0) {
                ind -= 1;
            } else break;
        }
        if (ind == 0) {
            return path[0..1];
        } else return path[0 .. ind + 1];
    }

    return path;
}

pub fn dataDirs(allocator: std.mem.Allocator, env: []const []const u8) error{OutOfMemory}![][]u8 {
    return resolveSystemDirs(allocator, env, "XDG_DATA_DIRS", "/usr/local/share:/usr/share");
}
pub fn configDirs(allocator: std.mem.Allocator, env: []const []const u8) error{OutOfMemory}![][]u8 {
    return resolveSystemDirs(allocator, env, "XDG_CONFIG_DIRS", "/etc/xdg");
}

pub fn findConfigFile(allo: std.mem.Allocator, env: []const []const u8, relativePath: []const u8) error{ OutOfMemory, InvalidSubpath }!?[]u8 {
    return findRelativeFile(allo, env, relativePath, configHome, configDirs);
}
pub fn findDataFile(allo: std.mem.Allocator, env: []const []const u8, relativePath: []const u8) error{ OutOfMemory, InvalidSubpath }!?[]u8 {
    return findRelativeFile(allo, env, relativePath, dataHome, dataDirs);
}
pub fn runtimeDir(allocator: std.mem.Allocator, env: []const []const u8) RuntimeDirError![]u8 {
    const dir = getEnv(env, "XDG_RUNTIME_DIR") orelse return RuntimeDirError.MissingRuntimeDir;
    if (dir.len == 0) return RuntimeDirError.MissingRuntimeDir;
    const path = normalizeAbsPath(dir) orelse return RuntimeDirError.InvalidRuntimeDir;

    const c_path = try std.fmt.allocPrintSentinel(allocator, "{s}", .{path}, 0);
    defer allocator.free(c_path);
    var stx: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, c_path.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true }, &stx);
    const errorCode = linux.errno(rc);
    if (errorCode == .SUCCESS) {
        if ((stx.mode & linux.S.IFMT) != linux.S.IFDIR) return RuntimeDirError.NotDirectory;
        if (stx.uid != linux.getegid()) return RuntimeDirError.InvalidOwnership;
        if ((stx.mode & 0o7777) != 0o700) return RuntimeDirError.InvalidPermissions;
        return allocator.dupe(u8, path);
    }
    switch (errorCode) {
        .NOENT, .NOTDIR => return RuntimeDirError.RuntimeDirNotFound,
        .ACCES => return RuntimeDirError.AccessDenied,
        else => return RuntimeDirError.Unexpected,
    }
}
fn findRelativeFile(allo: std.mem.Allocator, env: []const []const u8, relativePath: []const u8, homeFunction: @TypeOf(configHome), dirsFunction: @TypeOf(configDirs)) error{ OutOfMemory, InvalidSubpath }!?[]u8 {
    var arena = std.heap.ArenaAllocator.init(allo);
    defer arena.deinit();
    const allocator = arena.allocator();

    var iter = std.mem.splitAny(u8, relativePath, "/");
    while (iter.next()) |section| {
        if (section.len == 0 or
            std.mem.eql(u8, section, "..") or
            std.mem.eql(u8, section, ".") or
            std.mem.containsAtLeastScalar(u8, section, 0, 1)) return error.InvalidSubpath;
    }
    if (homeFunction(allocator, env)) |homeDir| {
        const c_path = try std.fmt.allocPrintSentinel(allocator, "{s}/{s}", .{ homeDir, relativePath }, 0);
        var stx: linux.Statx = undefined;
        const rc = linux.statx(linux.AT.FDCWD, c_path.ptr, 0, .{ .TYPE = true }, &stx);
        if (linux.errno(rc) == .SUCCESS and (stx.mode & linux.S.IFMT) == linux.S.IFREG) {
            return try std.Io.Dir.path.join(allo, &.{ homeDir, relativePath });
        }
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidHome => {},
    }

    const pathList = try dirsFunction(allocator, env);
    for (pathList) |path| {
        const c_path = try std.fmt.allocPrintSentinel(allocator, "{s}/{s}", .{ path, relativePath }, 0);
        var stx: linux.Statx = undefined;
        const rc = linux.statx(linux.AT.FDCWD, c_path.ptr, 0, .{ .TYPE = true }, &stx);
        if (linux.errno(rc) == .SUCCESS and (stx.mode & linux.S.IFMT) == linux.S.IFREG) {
            return try std.Io.Dir.path.join(allo, &.{ path, relativePath });
        }
    }
    return null;
}
fn resolveSystemDirs(allocator: std.mem.Allocator, env: []const []const u8, key: []const u8, defaultPathList: []const u8) error{OutOfMemory}![][]u8 {
    const dirs = getEnv(env, key) orelse defaultPathList;
    const pathList = try parsePathList(allocator, dirs);
    if (pathList.len > 0) {
        return pathList;
    } else {
        allocator.free(pathList);
        return try parsePathList(allocator, defaultPathList);
    }
}

fn getEnv(env: []const []const u8, key: []const u8) ?[]const u8 {
    for (env) |envPair| {
        const eqlIndex = std.mem.findPos(u8, envPair, 0, "=");
        if (eqlIndex) |ind| {
            if (std.mem.eql(u8, envPair[0..ind], key)) {
                return envPair[ind + 1 .. envPair.len];
            }
        }
    }

    return null;
}

fn genericHome(allocator: std.mem.Allocator, env: []const []const u8, envVariableName: []const u8, defaultSubdir: []const u8) ![]u8 {
    const value = getEnv(env, envVariableName);
    if (value) |val| {
        const trimmed: ?[]const u8 = test_normalizeAbsPath(val);
        if (trimmed) |good| {
            return try allocator.dupe(u8, good);
        }
    }
    const home = getEnv(env, "HOME");
    if (home) |homeValue| {
        const homePath = test_normalizeAbsPath(homeValue);
        if (homePath == null) return error.InvalidHome;
        const ch: []const u8 = if (std.mem.eql(u8, homePath.?, "/")) "" else "/";
        return try std.fmt.allocPrint(allocator, "{s}{s}{s}", .{ homePath.?, ch, defaultSubdir });
    }

    return error.InvalidHome;
}
