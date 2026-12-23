const std = @import("std");
const linux = std.os.linux;
const loop = @import("zcore").EventLoop;

fn openPipe() ![2]linux.fd_t {
    var fds: [2]linux.fd_t = undefined;
    const Flags = @typeInfo(@TypeOf(linux.pipe2)).@"fn".param_types[1].?;

    const flags: Flags = switch (@typeInfo(Flags)) {
        .@"struct" => .{ .CLOEXEC = true, .NONBLOCK = true },
        .int => linux.O.CLOEXEC | linux.O.NONBLOCK,
        else => unreachable,
    };
    const rc = linux.pipe2(&fds, flags);
    if (linux.errno(rc) != .SUCCESS) return error.Unexpected;
    return fds;
}

fn closePair(fds: [2]linux.fd_t) void {
    _ = linux.close(fds[0]);
    _ = linux.close(fds[1]);
}

fn createMemFd() !linux.fd_t {
    const Flags = @typeInfo(@TypeOf(linux.memfd_create)).@"fn".param_types[1].?;

    const flags: Flags = switch (@typeInfo(Flags)) {
        .int => 1,
        .@"struct" => .{ .CLOEXEC = true },
        else => unreachable,
    };
    const rc = linux.memfd_create("zcore_test", flags);
    if (linux.errno(rc) != .SUCCESS) return error.Unexpected;
    return @intCast(rc);
}

fn writeBytes(fd: linux.fd_t, data: []const u8) !void {
    const rc = linux.write(fd, data.ptr, data.len);
    if (linux.errno(rc) != .SUCCESS or rc != data.len) return error.Unexpected;
}

fn tryWriteBytes(fd: linux.fd_t, data: []const u8) linux.E {
    const rc = linux.write(fd, data.ptr, data.len);
    return linux.errno(rc);
}

fn drainFd(fd: linux.fd_t) usize {
    var total: usize = 0;
    var buf: [512]u8 = undefined;
    while (true) {
        const rc = linux.read(fd, &buf, buf.len);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) break;
                total += rc;
            },
            .INTR => continue,
            else => break,
        }
    }
    return total;
}

fn sendSelfSignal(sig: anytype) !void {
    const pid = linux.getpid();
    const KillSig = @typeInfo(@TypeOf(linux.kill)).@"fn".param_types[1].?;

    const arg: KillSig = switch (@typeInfo(KillSig)) {
        .@"enum" => sig,
        .int => switch (@typeInfo(@TypeOf(sig))) {
            .@"enum" => @intCast(@backingInt(sig)),
            .int, .comptime_int => @intCast(sig),
            else => unreachable,
        },
        else => unreachable,
    };
    const rc = linux.kill(pid, arg);
    if (linux.errno(rc) != .SUCCESS) return error.Unexpected;
}

fn sleepMs(ms: u64) void {
    var req = linux.timespec{
        .sec = @intCast(ms / 1000),
        .nsec = @intCast((ms % 1000) * 1_000_000),
    };
    var rem: linux.timespec = undefined;
    while (true) {
        const rc = linux.nanosleep(&req, &rem);
        if (linux.errno(rc) == .INTR) {
            req = rem;
            continue;
        }
        break;
    }
}

fn castCtx(comptime T: type, ctx: ?*anyopaque) *T {
    return @ptrCast(@alignCast(ctx.?));
}

fn noopIo(_: ?*anyopaque, _: linux.fd_t, _: loop.IoEvents) void {}
fn noopTimer(_: ?*anyopaque) void {}
fn noopSignal(_: ?*anyopaque, _: loop.Signal) void {}
fn noopHook(_: ?*anyopaque) void {}

test "init and deinit empty lifecycle" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    try std.testing.expect(!el.running);
    try std.testing.expect(!el.stop_requested);
    try el.step(0);
}

test "deinit closes owned timer and signal fds while preserving user fds and unblocking signals" {
    const pipe_fds = try openPipe();
    defer closePair(pipe_fds);

    var saved_timer_fd: linux.fd_t = -1;
    var saved_signal_fd: linux.fd_t = -1;

    {
        var el = try loop.EventLoop.init(std.testing.allocator);
        _ = try el.addFd(pipe_fds[0], .{ .readable = true }, noopIo, null);
        const canceled = try el.addTimer(500, 0, noopTimer, null);
        el.cancelTimer(canceled);
        _ = try el.addTimer(500, 500, noopTimer, null);
        try el.onSignal(.int, noopSignal, null);
        try el.onSignal(.term, noopSignal, null);

        for (el.slots.items) |slot| {
            if (slot.occupied and slot.kind == .timer) {
                saved_timer_fd = slot.fd;
            }
        }
        saved_signal_fd = el.signal_state.signal_fd.?;
        el.deinit();
    }

    try writeBytes(pipe_fds[1], "x");
    try std.testing.expectEqual(@as(usize, 1), drainFd(pipe_fds[0]));

    var scratch: [8]u8 = undefined;
    try std.testing.expectEqual(linux.E.BADF, linux.errno(linux.read(saved_timer_fd, &scratch, scratch.len)));
    try std.testing.expectEqual(linux.E.BADF, linux.errno(linux.read(saved_signal_fd, &scratch, scratch.len)));

    var current_mask = linux.sigemptyset();
    _ = linux.sigprocmask(linux.SIG.BLOCK, null, &current_mask);
    try std.testing.expect(!linux.sigismember(&current_mask, linux.SIG.INT));
    try std.testing.expect(!linux.sigismember(&current_mask, linux.SIG.TERM));
}

test "allocation failure branches across addFd addTimer onSignal and addBeforeSleep" {
    const pipe_fds = try openPipe();
    defer closePair(pipe_fds);

    var backing: [4096]u8 = undefined;

    var fd_ok = false;
    var timer_ok = false;
    var sig_ok = false;
    var hook_ok = false;

    var limit: usize = 0;
    while (limit <= backing.len) : (limit += 8) {
        if (!fd_ok) {
            var fba = std.heap.FixedBufferAllocator.init(backing[0..limit]);
            var el = try loop.EventLoop.init(fba.allocator());
            defer el.deinit();
            if (el.addFd(pipe_fds[0], .{ .readable = true }, noopIo, null)) |_| {
                fd_ok = true;
            } else |err| {
                try std.testing.expectEqual(error.OutOfMemory, err);
            }
        }
        if (!timer_ok) {
            var fba = std.heap.FixedBufferAllocator.init(backing[0..limit]);
            var el = try loop.EventLoop.init(fba.allocator());
            defer el.deinit();
            if (el.addTimer(50, 0, noopTimer, null)) |_| {
                timer_ok = true;
            } else |err| {
                try std.testing.expectEqual(error.OutOfMemory, err);
            }
        }
        if (!sig_ok) {
            var fba = std.heap.FixedBufferAllocator.init(backing[0..limit]);
            var el = try loop.EventLoop.init(fba.allocator());
            defer el.deinit();
            if (el.onSignal(.hup, noopSignal, null)) |_| {
                sig_ok = true;
            } else |err| {
                try std.testing.expectEqual(error.OutOfMemory, err);
            }
        }
        if (!hook_ok) {
            var fba = std.heap.FixedBufferAllocator.init(backing[0..limit]);
            var el = try loop.EventLoop.init(fba.allocator());
            defer el.deinit();
            if (el.addBeforeSleep(noopHook, null)) |_| {
                hook_ok = true;
            } else |err| {
                try std.testing.expectEqual(error.OutOfMemory, err);
            }
        }
        if (fd_ok and timer_ok and sig_ok and hook_ok) break;
    }

    try std.testing.expect(fd_ok and timer_ok and sig_ok and hook_ok);
}

test "addFd validation errors and slot rollback reuse" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    try std.testing.expectError(error.BadFileDescriptor, el.addFd(-1, .{ .readable = true }, noopIo, null));

    const temp_pipe = try openPipe();
    const closed_fd = temp_pipe[0];
    closePair(temp_pipe);
    try std.testing.expectError(error.BadFileDescriptor, el.addFd(closed_fd, .{ .readable = true }, noopIo, null));
    try std.testing.expectEqual(@as(usize, 1), el.free_slots.items.len);

    const mem_fd = try createMemFd();
    defer _ = linux.close(mem_fd);
    try std.testing.expectError(error.UnsupportedFileDescriptor, el.addFd(mem_fd, .{ .readable = true }, noopIo, null));

    const valid_pipe = try openPipe();
    defer closePair(valid_pipe);

    const h = try el.addFd(valid_pipe[0], .{ .readable = true }, noopIo, null);
    try std.testing.expectEqual(@as(usize, 0), el.free_slots.items.len);
    try std.testing.expectError(error.AlreadyRegistered, el.addFd(valid_pipe[0], .{ .readable = true }, noopIo, null));

    el.removeFd(h);
    try std.testing.expectEqual(@as(usize, 2), el.free_slots.items.len);
}

test "user io readable writable hangup and err dispatch with level-triggered semantics" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    const Record = struct {
        calls: usize = 0,
        last_fd: linux.fd_t = -1,
        last_events: loop.IoEvents = .{},

        fn onIo(ctx: ?*anyopaque, fd: linux.fd_t, events: loop.IoEvents) void {
            const self = castCtx(@This(), ctx);
            self.calls += 1;
            self.last_fd = fd;
            self.last_events = events;
        }
    };

    const p1 = try openPipe();
    defer _ = linux.close(p1[0]);

    var read_rec = Record{};
    var write_rec = Record{};

    const read_h = try el.addFd(p1[0], .{ .readable = true }, Record.onIo, &read_rec);
    const write_h = try el.addFd(p1[1], .{ .writable = true }, Record.onIo, &write_rec);

    try el.step(0);
    try std.testing.expectEqual(@as(usize, 0), read_rec.calls);
    try std.testing.expectEqual(@as(usize, 1), write_rec.calls);
    try std.testing.expect(write_rec.last_events.writable);
    try std.testing.expect(!write_rec.last_events.readable);

    el.removeFd(write_h);

    try writeBytes(p1[1], "abc");
    try el.step(0);
    try std.testing.expectEqual(@as(usize, 1), read_rec.calls);
    try std.testing.expectEqual(p1[0], read_rec.last_fd);
    try std.testing.expect(read_rec.last_events.readable);

    try el.step(0);
    try std.testing.expectEqual(@as(usize, 2), read_rec.calls);

    try std.testing.expectEqual(@as(usize, 3), drainFd(p1[0]));
    try el.step(0);
    try std.testing.expectEqual(@as(usize, 2), read_rec.calls);

    try el.modifyFd(read_h, .{ .readable = false, .writable = false });
    _ = linux.close(p1[1]);
    try el.step(0);
    try std.testing.expectEqual(@as(usize, 3), read_rec.calls);
    try std.testing.expect(read_rec.last_events.hangup);
    try std.testing.expect(!read_rec.last_events.readable);
    el.removeFd(read_h);

    const p2 = try openPipe();
    defer _ = linux.close(p2[1]);
    var err_rec = Record{};
    const err_h = try el.addFd(p2[1], .{ .readable = false, .writable = false }, Record.onIo, &err_rec);
    _ = linux.close(p2[0]);

    try el.step(0);
    try std.testing.expectEqual(@as(usize, 1), err_rec.calls);
    try std.testing.expect(err_rec.last_events.err);
    try std.testing.expect(!err_rec.last_events.writable);
    el.removeFd(err_h);
}

test "modifyFd validation errors and in-tick mask suppression" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    const bogus: loop.WatchHandle = @fromBackingInt((@as(u64, 99) << 32) | 1);
    try std.testing.expectError(error.InvalidHandle, el.modifyFd(bogus, .{ .readable = true }));

    const th = try el.addTimer(100, 0, noopTimer, null);
    const timer_as_watch: loop.WatchHandle = @fromBackingInt(@backingInt(th));
    try std.testing.expectError(error.InvalidHandle, el.modifyFd(timer_as_watch, .{ .readable = true }));
    el.cancelTimer(th);

    const p_closed = try openPipe();
    const closed_watch = try el.addFd(p_closed[0], .{ .readable = true }, noopIo, null);
    closePair(p_closed);
    try std.testing.expectError(error.BadFileDescriptor, el.modifyFd(closed_watch, .{ .writable = true }));
    el.removeFd(closed_watch);
    try std.testing.expectError(error.InvalidHandle, el.modifyFd(closed_watch, .{ .readable = true }));

    const pa = try openPipe();
    defer closePair(pa);
    const pb = try openPipe();
    defer closePair(pb);

    const PeerCtx = struct {
        el: *loop.EventLoop,
        ha: loop.WatchHandle = undefined,
        hb: loop.WatchHandle = undefined,
        a_ran: usize = 0,
        b_ran: usize = 0,
        suppressed: ?loop.WatchHandle = null,

        fn onA(ctx: ?*anyopaque, fd: linux.fd_t, _: loop.IoEvents) void {
            const self = castCtx(@This(), ctx);
            _ = drainFd(fd);
            self.a_ran += 1;
            if (self.b_ran == 0 and self.suppressed == null) {
                self.el.modifyFd(self.hb, .{ .readable = false, .writable = false }) catch unreachable;
                self.suppressed = self.hb;
            }
        }

        fn onB(ctx: ?*anyopaque, fd: linux.fd_t, _: loop.IoEvents) void {
            const self = castCtx(@This(), ctx);
            _ = drainFd(fd);
            self.b_ran += 1;
            if (self.a_ran == 0 and self.suppressed == null) {
                self.el.modifyFd(self.ha, .{ .readable = false, .writable = false }) catch unreachable;
                self.suppressed = self.ha;
            }
        }
    };

    var peer = PeerCtx{ .el = &el };
    peer.ha = try el.addFd(pa[0], .{ .readable = true }, PeerCtx.onA, &peer);
    peer.hb = try el.addFd(pb[0], .{ .readable = true }, PeerCtx.onB, &peer);

    try writeBytes(pa[1], "1");
    try writeBytes(pb[1], "2");

    try el.step(0);
    try std.testing.expectEqual(@as(usize, 1), peer.a_ran + peer.b_ran);
    try std.testing.expect(peer.suppressed != null);

    try el.step(0);
    try std.testing.expectEqual(@as(usize, 1), peer.a_ran + peer.b_ran);

    try el.modifyFd(peer.suppressed.?, .{ .readable = true });
    try el.step(0);
    try std.testing.expectEqual(@as(usize, 1), peer.a_ran);
    try std.testing.expectEqual(@as(usize, 1), peer.b_ran);
}

test "removeFd idempotency stale generation protection and mid-batch slot recycling" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    el.removeFd(@fromBackingInt((@as(u64, 50) << 32) | 1));

    const th = try el.addTimer(200, 0, noopTimer, null);
    el.removeFd(@fromBackingInt(@backingInt(th)));
    el.cancelTimer(th);

    const pa = try openPipe();
    defer closePair(pa);
    const pb = try openPipe();
    defer closePair(pb);
    const pc = try openPipe();
    defer closePair(pc);

    const BatchCtx = struct {
        el: *loop.EventLoop,
        ha: loop.WatchHandle = undefined,
        hb: loop.WatchHandle = undefined,
        hc: ?loop.WatchHandle = null,
        pc_read: linux.fd_t,
        a_count: usize = 0,
        b_count: usize = 0,
        c_count: usize = 0,
        retired: ?loop.WatchHandle = null,

        fn onC(ctx: ?*anyopaque, fd: linux.fd_t, _: loop.IoEvents) void {
            const self = castCtx(@This(), ctx);
            _ = drainFd(fd);
            self.c_count += 1;
        }

        fn onA(ctx: ?*anyopaque, fd: linux.fd_t, _: loop.IoEvents) void {
            const self = castCtx(@This(), ctx);
            _ = drainFd(fd);
            self.a_count += 1;
            if (self.b_count == 0 and self.retired == null) {
                self.retired = self.hb;
                self.el.removeFd(self.hb);
                self.hc = self.el.addFd(self.pc_read, .{ .readable = true }, onC, self) catch unreachable;
            }
        }

        fn onB(ctx: ?*anyopaque, fd: linux.fd_t, _: loop.IoEvents) void {
            const self = castCtx(@This(), ctx);
            _ = drainFd(fd);
            self.b_count += 1;
            if (self.a_count == 0 and self.retired == null) {
                self.retired = self.ha;
                self.el.removeFd(self.ha);
                self.hc = self.el.addFd(self.pc_read, .{ .readable = true }, onC, self) catch unreachable;
            }
        }
    };

    var state = BatchCtx{ .el = &el, .pc_read = pc[0] };
    state.ha = try el.addFd(pa[0], .{ .readable = true }, BatchCtx.onA, &state);
    state.hb = try el.addFd(pb[0], .{ .readable = true }, BatchCtx.onB, &state);

    try writeBytes(pa[1], "a");
    try writeBytes(pb[1], "b");

    try el.step(0);
    try std.testing.expectEqual(@as(usize, 1), state.a_count + state.b_count);
    try std.testing.expectEqual(@as(usize, 0), state.c_count);
    try std.testing.expect(state.hc != null);

    try std.testing.expectEqual(@backingInt(state.retired.?) >> 32, @backingInt(state.hc.?) >> 32);
    try std.testing.expect(@backingInt(state.retired.?) != @backingInt(state.hc.?));

    el.removeFd(state.retired.?);
    try std.testing.expectError(error.InvalidHandle, el.modifyFd(state.retired.?, .{ .readable = true }));

    try writeBytes(pc[1], "c");
    try el.step(0);
    try std.testing.expectEqual(@as(usize, 1), state.c_count);
}

test "timers immediate one-shot repeating overrun coalescing and cancelTimer edge cases" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    const max_h = try el.addTimer(std.math.maxInt(u64), 0, noopTimer, null);
    el.cancelTimer(max_h);

    el.cancelTimer(@fromBackingInt((@as(u64, 77) << 32) | 1));
    const p = try openPipe();
    defer closePair(p);
    const wh = try el.addFd(p[0], .{ .readable = true }, noopIo, null);
    el.cancelTimer(@fromBackingInt(@backingInt(wh)));
    el.removeFd(wh);

    const SelfCancelCtx = struct {
        el: *loop.EventLoop,
        handle: loop.TimerHandle = undefined,
        peer: loop.TimerHandle = undefined,
        fired: usize = 0,
        peer_fired: usize = 0,

        fn onFirst(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.fired += 1;
            self.el.cancelTimer(self.handle);
            self.el.cancelTimer(self.peer);
        }

        fn onPeer(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.peer_fired += 1;
            self.el.cancelTimer(self.peer);
            self.el.cancelTimer(self.handle);
        }
    };

    var sc = SelfCancelCtx{ .el = &el };
    sc.handle = try el.addTimer(0, 0, SelfCancelCtx.onFirst, &sc);
    sc.peer = try el.addTimer(0, 0, SelfCancelCtx.onPeer, &sc);

    try el.step(50);
    try std.testing.expectEqual(@as(usize, 1), sc.fired + sc.peer_fired);
    try el.step(0);
    try std.testing.expectEqual(@as(usize, 1), sc.fired + sc.peer_fired);

    var repeat_count: usize = 0;
    const RepeatCb = struct {
        fn fire(ctx: ?*anyopaque) void {
            const counter = castCtx(usize, ctx);
            counter.* += 1;
        }
    };

    const rep = try el.addTimer(4, 4, RepeatCb.fire, &repeat_count);
    try el.step(100);
    try std.testing.expectEqual(@as(usize, 1), repeat_count);

    sleepMs(20);
    try el.step(0);
    try std.testing.expectEqual(@as(usize, 2), repeat_count);

    try el.step(0);
    try std.testing.expectEqual(@as(usize, 2), repeat_count);

    el.cancelTimer(rep);
    el.cancelTimer(rep);
    sleepMs(10);
    try el.step(0);
    try std.testing.expectEqual(@as(usize, 2), repeat_count);
}

test "signals registration replacement multi-signal delivery and handler dispatch" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    const SigRecord = struct {
        v1_calls: usize = 0,
        seen: [4]usize = .{ 0, 0, 0, 0 },

        fn onV1(ctx: ?*anyopaque, _: loop.Signal) void {
            const self = castCtx(@This(), ctx);
            self.v1_calls += 1;
        }

        fn onV2(ctx: ?*anyopaque, sig: loop.Signal) void {
            const self = castCtx(@This(), ctx);
            self.seen[@backingInt(sig)] += 1;
        }
    };

    var rec = SigRecord{};
    try el.onSignal(.int, SigRecord.onV1, &rec);
    try el.onSignal(.int, SigRecord.onV2, &rec);
    try el.onSignal(.term, SigRecord.onV2, &rec);
    try el.onSignal(.hup, SigRecord.onV2, &rec);
    try el.onSignal(.chld, SigRecord.onV2, &rec);

    try sendSelfSignal(linux.SIG.INT);
    try sendSelfSignal(linux.SIG.TERM);
    try sendSelfSignal(linux.SIG.HUP);
    try sendSelfSignal(linux.SIG.CHLD);

    try el.step(100);

    try std.testing.expectEqual(@as(usize, 0), rec.v1_calls);
    try std.testing.expectEqual(@as(usize, 1), rec.seen[@backingInt(loop.Signal.int)]);
    try std.testing.expectEqual(@as(usize, 1), rec.seen[@backingInt(loop.Signal.term)]);
    try std.testing.expectEqual(@as(usize, 1), rec.seen[@backingInt(loop.Signal.hup)]);
    try std.testing.expectEqual(@as(usize, 1), rec.seen[@backingInt(loop.Signal.chld)]);
}

test "pre-sleep hooks ordering mid-tick mutation stale handles and pre-wait stop" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    el.removeBeforeSleep(@fromBackingInt((@as(u64, 42) << 32) | 1));

    const p = try openPipe();
    defer closePair(p);
    var pipe_hits: usize = 0;
    const PipeCb = struct {
        fn onRead(ctx: ?*anyopaque, fd: linux.fd_t, _: loop.IoEvents) void {
            _ = drainFd(fd);
            castCtx(usize, ctx).* += 1;
        }
    };
    _ = try el.addFd(p[0], .{ .readable = true }, PipeCb.onRead, &pipe_hits);

    const HookState = struct {
        el: *loop.EventLoop,
        hb: loop.HookHandle = undefined,
        hc: loop.HookHandle = undefined,
        he: ?loop.HookHandle = null,
        log: [8]u8 = undefined,
        len: usize = 0,

        fn push(self: *@This(), tag: u8) void {
            self.log[self.len] = tag;
            self.len += 1;
        }

        fn hookA(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.push('A');
            self.el.removeBeforeSleep(self.hb);
        }

        fn hookB(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.push('B');
        }

        fn hookC(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.push('C');
            if (self.he == null) {
                self.he = self.el.addBeforeSleep(hookE, self) catch unreachable;
            }
            self.el.removeBeforeSleep(self.hc);
        }

        fn hookD(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.push('D');
        }

        fn hookE(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.push('E');
            self.el.stop();
        }
    };

    var hs = HookState{ .el = &el };
    const ha = try el.addBeforeSleep(HookState.hookA, &hs);
    hs.hb = try el.addBeforeSleep(HookState.hookB, &hs);
    hs.hc = try el.addBeforeSleep(HookState.hookC, &hs);
    const hd = try el.addBeforeSleep(HookState.hookD, &hs);

    try el.step(0);
    try std.testing.expectEqualSlices(u8, "ACD", hs.log[0..hs.len]);
    try std.testing.expect(hs.he != null);

    el.removeBeforeSleep(hs.hb);
    el.removeBeforeSleep(hs.hc);

    try writeBytes(p[1], "z");
    try el.step(0);
    try std.testing.expectEqualSlices(u8, "ACDADE", hs.log[0..hs.len]);
    try std.testing.expectEqual(@as(usize, 0), pipe_hits);

    el.removeBeforeSleep(hs.he.?);
    el.removeBeforeSleep(ha);
    el.removeBeforeSleep(hd);

    try el.step(0);
    try std.testing.expectEqual(@as(usize, 1), pipe_hits);
}

test "step positive timeout batch saturation above 64 fds and run stop re-entrancy" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    try el.step(8);

    const pipe_count = 72;
    var pipes: [pipe_count][2]linux.fd_t = undefined;
    var handles: [pipe_count]loop.WatchHandle = undefined;
    var initialized: usize = 0;
    defer {
        for (pipes[0..initialized]) |pair| closePair(pair);
    }

    var total_reads: usize = 0;
    const DrainCb = struct {
        fn onRead(ctx: ?*anyopaque, fd: linux.fd_t, _: loop.IoEvents) void {
            const n = drainFd(fd);
            castCtx(usize, ctx).* += n;
        }
    };

    while (initialized < pipe_count) : (initialized += 1) {
        pipes[initialized] = try openPipe();
        handles[initialized] = try el.addFd(pipes[initialized][0], .{ .readable = true }, DrainCb.onRead, &total_reads);
        try writeBytes(pipes[initialized][1], "x");
    }

    try el.step(0);
    try std.testing.expectEqual(@as(usize, 64), total_reads);

    try el.step(0);
    try std.testing.expectEqual(@as(usize, 72), total_reads);

    for (handles) |h| el.removeFd(h);

    const RunCtx = struct {
        el: *loop.EventLoop,
        ticks: usize = 0,
        saw_already_running: bool = false,

        fn onTick(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.ticks += 1;
            if (self.ticks == 1) {
                if (self.el.run()) |_| {} else |err| {
                    self.saw_already_running = (err == error.AlreadyRunning);
                }
            }
            if (self.ticks >= 3) {
                self.el.stop();
            }
        }
    };

    var rc = RunCtx{ .el = &el };
    const th = try el.addTimer(1, 2, RunCtx.onTick, &rc);
    try el.run();
    try std.testing.expect(rc.saw_already_running);
    try std.testing.expectEqual(@as(usize, 3), rc.ticks);

    rc.ticks = 2;
    try el.run();
    try std.testing.expectEqual(@as(usize, 3), rc.ticks);
    el.cancelTimer(th);
}

test "e2e simulated wayland compositor frame flush backpressure and shutdown" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    const c1_in = try openPipe();
    defer closePair(c1_in);
    const c1_out = try openPipe();
    defer closePair(c1_out);

    const c2_in = try openPipe();
    defer _ = linux.close(c2_in[0]);
    var c2_peer_open = true;
    defer if (c2_peer_open) {
        _ = linux.close(c2_in[1]);
    };

    const evdev = try openPipe();
    defer closePair(evdev);

    const CompositorSim = struct {
        allocator: std.mem.Allocator,
        el: *loop.EventLoop,
        c1_in_watch: loop.WatchHandle = undefined,
        c1_out_watch: loop.WatchHandle = undefined,
        c2_in_watch: ?loop.WatchHandle = null,
        evdev_watch: loop.WatchHandle = undefined,
        c1_out_write_fd: linux.fd_t,
        c1_out_peer_read_fd: linux.fd_t,
        c2_peer_write_fd: linux.fd_t,
        c2_peer_open: *bool,
        outbox: std.ArrayList(u8) = .empty,
        backpressured: bool = false,
        saw_backpressure: bool = false,
        flushed_bytes: usize = 0,
        consumed_by_client: usize = 0,
        key_repeats: usize = 0,
        c2_disconnected: bool = false,
        repeat_timer: ?loop.TimerHandle = null,
        phase: u8 = 0,

        fn deinit(self: *@This()) void {
            self.outbox.deinit(self.allocator);
        }

        fn flushClients(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            while (self.outbox.items.len > 0) {
                const chunk = self.outbox.items;
                const rc = linux.write(self.c1_out_write_fd, chunk.ptr, chunk.len);
                switch (linux.errno(rc)) {
                    .SUCCESS => {
                        self.flushed_bytes += rc;
                        self.outbox.replaceRangeAssumeCapacity(0, rc, &.{});
                    },
                    .AGAIN => {
                        if (!self.backpressured) {
                            self.backpressured = true;
                            self.saw_backpressure = true;
                            self.el.modifyFd(self.c1_out_watch, .{ .writable = true }) catch unreachable;
                        }
                        return;
                    },
                    else => unreachable,
                }
            }
            if (self.backpressured) {
                self.backpressured = false;
                self.el.modifyFd(self.c1_out_watch, .{ .writable = false }) catch unreachable;
            }
        }

        fn onClient1OutWritable(ctx: ?*anyopaque, _: linux.fd_t, events: loop.IoEvents) void {
            const self = castCtx(@This(), ctx);
            if (events.writable) {
                flushClients(self);
            }
        }

        fn onClient1In(ctx: ?*anyopaque, fd: linux.fd_t, _: loop.IoEvents) void {
            _ = castCtx(@This(), ctx);
            _ = drainFd(fd);
        }

        fn onClient2In(ctx: ?*anyopaque, fd: linux.fd_t, events: loop.IoEvents) void {
            const self = castCtx(@This(), ctx);
            _ = drainFd(fd);
            if (events.hangup) {
                if (self.c2_in_watch) |w| {
                    self.el.removeFd(w);
                    self.c2_in_watch = null;
                }
                self.c2_disconnected = true;
                sendSelfSignal(linux.SIG.TERM) catch unreachable;
            }
        }

        fn onEvdev(ctx: ?*anyopaque, fd: linux.fd_t, _: loop.IoEvents) void {
            const self = castCtx(@This(), ctx);
            const n = drainFd(fd);
            if (n == 0) return;

            var packet: [4096]u8 = undefined;
            @memset(&packet, 0xAB);
            var i: usize = 0;
            while (i < 48) : (i += 1) {
                self.outbox.appendSlice(self.allocator, &packet) catch unreachable;
            }

            if (self.repeat_timer == null) {
                self.repeat_timer = self.el.addTimer(2, 2, onKeyRepeat, self) catch unreachable;
            }
        }

        fn onKeyRepeat(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.key_repeats += 1;

            if (self.saw_backpressure and self.outbox.items.len > 0) {
                self.consumed_by_client += drainFd(self.c1_out_peer_read_fd);
            }

            if (self.key_repeats >= 3 and self.outbox.items.len == 0) {
                if (self.repeat_timer) |t| {
                    self.el.cancelTimer(t);
                    self.repeat_timer = null;
                }
                self.consumed_by_client += drainFd(self.c1_out_peer_read_fd);
                if (self.c2_peer_open.*) {
                    _ = linux.close(self.c2_peer_write_fd);
                    self.c2_peer_open.* = false;
                }
            }
        }

        fn onShutdown(ctx: ?*anyopaque, sig: loop.Signal) void {
            const self = castCtx(@This(), ctx);
            if (sig == .term) {
                self.el.stop();
            }
        }
    };

    var sim = CompositorSim{
        .allocator = std.testing.allocator,
        .el = &el,
        .c1_out_write_fd = c1_out[1],
        .c1_out_peer_read_fd = c1_out[0],
        .c2_peer_write_fd = c2_in[1],
        .c2_peer_open = &c2_peer_open,
    };
    defer sim.deinit();

    sim.c1_in_watch = try el.addFd(c1_in[0], .{ .readable = true }, CompositorSim.onClient1In, &sim);
    sim.c1_out_watch = try el.addFd(c1_out[1], .{ .writable = false }, CompositorSim.onClient1OutWritable, &sim);
    sim.c2_in_watch = try el.addFd(c2_in[0], .{ .readable = true }, CompositorSim.onClient2In, &sim);
    sim.evdev_watch = try el.addFd(evdev[0], .{ .readable = true }, CompositorSim.onEvdev, &sim);
    _ = try el.addBeforeSleep(CompositorSim.flushClients, &sim);
    try el.onSignal(.term, CompositorSim.onShutdown, &sim);

    try writeBytes(c1_in[1], "hello");
    try writeBytes(evdev[1], "motion+keydown");

    try el.run();

    try std.testing.expect(sim.saw_backpressure);
    try std.testing.expect(!sim.backpressured);
    try std.testing.expectEqual(@as(usize, 0), sim.outbox.items.len);
    try std.testing.expectEqual(@as(usize, 48 * 4096), sim.flushed_bytes);
    try std.testing.expectEqual(sim.flushed_bytes, sim.consumed_by_client);
    try std.testing.expect(sim.key_repeats >= 3);
    try std.testing.expect(sim.c2_disconnected);
}

test "e2e high-churn slot recycling and stale handle stress workload" {
    var el = try loop.EventLoop.init(std.testing.allocator);
    defer el.deinit();

    const ChurnDriver = struct {
        allocator: std.mem.Allocator,
        el: *loop.EventLoop,
        round: usize = 0,
        max_rounds: usize = 24,
        io_events_processed: usize = 0,
        one_shots_fired: usize = 0,
        hooks_fired: usize = 0,
        signals_fired: usize = 0,
        active_pipes: [4][2]linux.fd_t = undefined,
        active_watches: [4]loop.WatchHandle = undefined,
        stale_watches: std.ArrayList(loop.WatchHandle) = .empty,
        stale_timers: std.ArrayList(loop.TimerHandle) = .empty,
        stale_hooks: std.ArrayList(loop.HookHandle) = .empty,
        transient_hook: ?loop.HookHandle = null,

        fn initPipes(self: *@This()) !void {
            for (&self.active_pipes, 0..) |*pair, i| {
                pair.* = try openPipe();
                self.active_watches[i] = try self.el.addFd(pair[0], .{ .readable = true }, onPipeIo, self);
            }
        }

        fn deinit(self: *@This()) void {
            for (self.active_pipes) |pair| closePair(pair);
            self.stale_watches.deinit(self.allocator);
            self.stale_timers.deinit(self.allocator);
            self.stale_hooks.deinit(self.allocator);
        }

        fn onTransientHook(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.hooks_fired += 1;
            if (self.transient_hook) |h| {
                self.stale_hooks.append(self.allocator, h) catch unreachable;
                self.el.removeBeforeSleep(h);
                self.transient_hook = null;
            }
        }

        fn onOneShot(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.one_shots_fired += 1;
        }

        fn onPipeIo(ctx: ?*anyopaque, fd: linux.fd_t, _: loop.IoEvents) void {
            const self = castCtx(@This(), ctx);
            self.io_events_processed += drainFd(fd);
        }

        fn onHup(ctx: ?*anyopaque, sig: loop.Signal) void {
            const self = castCtx(@This(), ctx);
            if (sig == .hup) self.signals_fired += 1;
        }

        fn onHeartbeat(ctx: ?*anyopaque) void {
            const self = castCtx(@This(), ctx);
            self.round += 1;

            for (self.stale_watches.items) |sw| {
                self.el.removeFd(sw);
                _ = self.el.modifyFd(sw, .{ .readable = true }) catch {};
            }
            for (self.stale_timers.items) |st| {
                self.el.cancelTimer(st);
            }
            for (self.stale_hooks.items) |sh| {
                self.el.removeBeforeSleep(sh);
            }

            const slot_idx = self.round % 4;
            const old_watch = self.active_watches[slot_idx];
            self.stale_watches.append(self.allocator, old_watch) catch unreachable;
            self.el.removeFd(old_watch);
            closePair(self.active_pipes[slot_idx]);

            self.active_pipes[slot_idx] = openPipe() catch unreachable;
            self.active_watches[slot_idx] = self.el.addFd(
                self.active_pipes[slot_idx][0],
                .{ .readable = true },
                onPipeIo,
                self,
            ) catch unreachable;

            writeBytes(self.active_pipes[slot_idx][1], "p") catch unreachable;

            const doomed_timer = self.el.addTimer(500, 0, onOneShot, self) catch unreachable;
            self.el.cancelTimer(doomed_timer);
            self.stale_timers.append(self.allocator, doomed_timer) catch unreachable;

            const live_timer = self.el.addTimer(0, 0, onOneShot, self) catch unreachable;
            self.stale_timers.append(self.allocator, live_timer) catch unreachable;

            if (self.transient_hook == null) {
                self.transient_hook = self.el.addBeforeSleep(onTransientHook, self) catch unreachable;
            }

            if (self.round % 6 == 0) {
                sendSelfSignal(linux.SIG.HUP) catch unreachable;
            }

            if (self.round >= self.max_rounds) {
                self.el.stop();
            }
        }
    };

    var driver = ChurnDriver{
        .allocator = std.testing.allocator,
        .el = &el,
    };
    try driver.initPipes();
    defer driver.deinit();

    try el.onSignal(.hup, ChurnDriver.onHup, &driver);
    const beat = try el.addTimer(1, 1, ChurnDriver.onHeartbeat, &driver);
    defer el.cancelTimer(beat);

    try el.run();

    try el.step(10);

    try std.testing.expectEqual(driver.max_rounds, driver.round);
    try std.testing.expectEqual(driver.max_rounds, driver.io_events_processed);
    try std.testing.expectEqual(driver.max_rounds, driver.one_shots_fired);
    try std.testing.expectEqual(driver.max_rounds, driver.hooks_fired);
    try std.testing.expectEqual(@as(usize, 4), driver.signals_fired);
    try std.testing.expectEqual(linux.E.SUCCESS, tryWriteBytes(driver.active_pipes[0][1], "ok"));
}
