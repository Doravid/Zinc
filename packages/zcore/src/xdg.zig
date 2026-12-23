const std = @import("std");
const linux = std.os.linux;
pub const test_getEnv = getEnv;
pub const test_normalizeAbsPath = normalizeAbsPath;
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
