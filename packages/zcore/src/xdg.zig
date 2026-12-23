const std = @import("std");
const linux = std.os.linux;

pub fn dataHome(allocator: std.mem.Allocator, env: []const []const u8) ![]const u8 {
    const value = getEnv(env, "XDG_DATA_HOME");
    if (value) |val| {
        const trimmed: ?[]const u8 = normalizeAbsPath(val);
        if (trimmed) |good| {
            return good;
        }
    } else {
        const home = getEnv(env, "HOME");
        if (home) |homeValue| {
            const homePath = normalizeAbsPath(homeValue);
            if (homePath == null) return error.InvalidHomePath;
            const ch: []const u8 = if (std.mem.eql(u8, homePath.?, "/")) "" else "/";
            return try std.fmt.allocPrint(allocator, "{s}{s}.local/share", .{ homePath.?, ch });
        }
    }

    return error.UnknownError;
}

pub fn configHome() void {}
pub fn stateHome() void {}

pub fn cacheHome() void {}

pub fn getEnv(env: []const []const u8, key: []const u8) ?[]const u8 {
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

pub fn normalizeAbsPath(path: []const u8) ?[]const u8 {
    if (path.len == 0 or path[0] != '/') return null;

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
