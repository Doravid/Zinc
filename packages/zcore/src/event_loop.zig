const std = @import("std");
const linux = std.os.linux;

pub const WatchHandle = enum(u64) { _ };
pub const TimerHandle = enum(u64) { _ };
pub const HookHandle = enum(u64) { _ };

pub const IoEvents = packed struct {
    readable: bool = false,
    writable: bool = false,
    hangup: bool = false,
    err: bool = false,
};

pub const Signal = enum(u2) {
    int = 0,
    term = 1,
    hup = 2,
    chld = 3,
};

pub const IoCallback = *const fn (ctx: ?*anyopaque, fd: linux.fd_t, events: IoEvents) void;
pub const TimerCallback = *const fn (ctx: ?*anyopaque) void;
pub const SignalCallback = *const fn (ctx: ?*anyopaque, sig: Signal) void;
pub const HookCallback = *const fn (ctx: ?*anyopaque) void;

const Token = struct {
    index: u32,
    generation: u32,

    fn pack(self: Token) u64 {
        return (@as(u64, self.index) << 32) | self.generation;
    }

    fn unpack(raw: u64) Token {
        return .{
            .index = @intCast(raw >> 32),
            .generation = @truncate(raw),
        };
    }

    fn toHandle(self: Token, comptime Handle: type) Handle {
        return @fromBackingInt(self.pack());
    }

    fn fromHandle(handle: anytype) Token {
        return unpack(@backingInt(handle));
    }
};

const SlotKind = union(enum) {
    user_io: struct {
        requested_mask: IoEvents,
        cb: IoCallback,
        ctx: ?*anyopaque,
    },
    timer: struct {
        one_shot: bool,
        cb: TimerCallback,
        ctx: ?*anyopaque,
    },
    signal: void,
};

const SlotRecord = struct {
    occupied: bool,
    generation: u32 = 1,
    fd: linux.fd_t,
    kind: SlotKind,
};

const HookRecord = struct {
    occupied: bool,
    generation: u32 = 1,
    cb: HookCallback,
    ctx: ?*anyopaque,
};

const SignalHandler = struct {
    cb: SignalCallback,
    ctx: ?*anyopaque,
};

const SignalState = struct {
    signal_fd: ?linux.fd_t = null,
    blocked_sigset: linux.sigset_t = linux.sigemptyset(),
    signal_handlers: [4]?SignalHandler = .{ null, null, null, null },
};

const PreSleepHookState = struct {
    hooks: std.ArrayList(HookRecord) = .empty,
    free_hooks: std.ArrayList(u32) = .empty,
    hook_order: std.ArrayList(HookHandle) = .empty,
    hook_scratch: std.ArrayList(HookHandle) = .empty,
};

fn nextGeneration(gen: u32) u32 {
    const next = gen +% 1;
    return if (next == 0) 1 else next;
}

fn epollEventsFromMask(mask: IoEvents) u32 {
    var events: u32 = 0;
    if (mask.readable) events |= linux.EPOLL.IN;
    if (mask.writable) events |= linux.EPOLL.OUT;
    return events;
}

fn epollCtl(epoll_fd: linux.fd_t, op: u32, fd: linux.fd_t, ev: ?*linux.epoll_event) !void {
    const rc = linux.epoll_ctl(epoll_fd, op, fd, ev);
    switch (linux.errno(rc)) {
        .SUCCESS => {},
        .BADF, .NOENT => return error.BadFileDescriptor,
        .EXIST => return error.AlreadyRegistered,
        .PERM => return error.UnsupportedFileDescriptor,
        .NOMEM, .NOSPC => return error.SystemResources,
        else => return error.Unexpected,
    }
}

fn msToTimespec(ms: u64, clamp_zero_to_1ns: bool) !linux.timespec {
    if (ms == 0 and clamp_zero_to_1ns) {
        return .{ .sec = 0, .nsec = 1 };
    }
    const SecInt = @TypeOf(@as(linux.timespec, undefined).sec);
    const NsecInt = @TypeOf(@as(linux.timespec, undefined).nsec);
    const sec = std.math.cast(SecInt, ms / 1000) orelse return error.InvalidTimeout;
    const nsec: NsecInt = @intCast((ms % 1000) * 1_000_000);
    return .{ .sec = sec, .nsec = nsec };
}

fn monotonicNs() !u64 {
    var ts: linux.timespec = undefined;
    const rc = linux.clock_gettime(.MONOTONIC, &ts);
    if (linux.errno(rc) != .SUCCESS or ts.sec < 0 or ts.nsec < 0) return error.Unexpected;
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

fn sigToU32(s: anytype) u32 {
    return switch (@typeInfo(@TypeOf(s))) {
        .@"enum" => @intCast(@backingInt(s)),
        .int, .comptime_int => @intCast(s),
        else => unreachable,
    };
}

pub const EventLoop = struct {
    allocator: std.mem.Allocator,
    epoll_fd: linux.fd_t,
    running: bool,
    stop_requested: bool,
    slots: std.ArrayList(SlotRecord),
    free_slots: std.ArrayList(u32),
    signal_state: SignalState,
    hook_state: PreSleepHookState,

    pub const InitError = error{
        ProcessFdQuotaExceeded,
        SystemFdQuotaExceeded,
        OutOfMemory,
        Unexpected,
    };

    pub fn init(allocator: std.mem.Allocator) InitError!EventLoop {
        const rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        const epoll_fd: linux.fd_t = switch (linux.errno(rc)) {
            .SUCCESS => @intCast(rc),
            .MFILE => return error.ProcessFdQuotaExceeded,
            .NFILE => return error.SystemFdQuotaExceeded,
            .NOMEM => return error.OutOfMemory,
            else => return error.Unexpected,
        };

        return .{
            .allocator = allocator,
            .epoll_fd = epoll_fd,
            .running = false,
            .stop_requested = false,
            .slots = .empty,
            .free_slots = .empty,
            .signal_state = .{},
            .hook_state = .{},
        };
    }

    pub fn deinit(self: *EventLoop) void {
        for (self.slots.items) |slot| {
            if (slot.occupied and slot.kind == .timer) {
                _ = linux.close(slot.fd);
            }
        }
        if (self.signal_state.signal_fd) |sfd| {
            _ = linux.close(sfd);
            _ = linux.sigprocmask(linux.SIG.UNBLOCK, &self.signal_state.blocked_sigset, null);
        }
        _ = linux.close(self.epoll_fd);

        self.free_slots.deinit(self.allocator);
        self.slots.deinit(self.allocator);

        self.hook_state.free_hooks.deinit(self.allocator);
        self.hook_state.hook_order.deinit(self.allocator);
        self.hook_state.hook_scratch.deinit(self.allocator);
        self.hook_state.hooks.deinit(self.allocator);
    }

    pub fn addFd(self: *EventLoop, fd: linux.fd_t, mask: IoEvents, cb: IoCallback, ctx: ?*anyopaque) !WatchHandle {
        if (fd < 0) return error.BadFileDescriptor;
        try self.reserveSlot();

        const token = try self.attachSlotAssumeCapacity(fd, epollEventsFromMask(mask), .{
            .user_io = .{
                .requested_mask = .{
                    .readable = mask.readable,
                    .writable = mask.writable,
                },
                .cb = cb,
                .ctx = ctx,
            },
        });
        return token.toHandle(WatchHandle);
    }

    pub fn modifyFd(self: *EventLoop, handle: WatchHandle, mask: IoEvents) !void {
        const token = Token.fromHandle(handle);
        const slot = self.getValidSlot(token) orelse return error.InvalidHandle;
        if (slot.kind != .user_io) return error.InvalidHandle;

        var ev = linux.epoll_event{
            .events = epollEventsFromMask(mask),
            .data = .{ .u64 = token.pack() },
        };
        try epollCtl(self.epoll_fd, linux.EPOLL.CTL_MOD, slot.fd, &ev);

        slot.kind.user_io.requested_mask = .{
            .readable = mask.readable,
            .writable = mask.writable,
        };
    }

    pub fn removeFd(self: *EventLoop, handle: WatchHandle) void {
        const token = Token.fromHandle(handle);
        const slot = self.getValidSlot(token) orelse return;
        if (slot.kind != .user_io) return;
        self.detachAndReleaseSlot(token.index, false);
    }

    pub fn addTimer(self: *EventLoop, initial_ms: u64, interval_ms: u64, cb: TimerCallback, ctx: ?*anyopaque) !TimerHandle {
        const timer_spec = linux.itimerspec{
            .it_interval = try msToTimespec(interval_ms, false),
            .it_value = try msToTimespec(initial_ms, true),
        };

        try self.reserveSlot();

        const create_rc = linux.timerfd_create(.MONOTONIC, .{ .CLOEXEC = true, .NONBLOCK = true });
        const timer_fd: linux.fd_t = switch (linux.errno(create_rc)) {
            .SUCCESS => @intCast(create_rc),
            .MFILE => return error.ProcessFdQuotaExceeded,
            .NFILE => return error.SystemFdQuotaExceeded,
            .NOMEM => return error.OutOfMemory,
            else => return error.Unexpected,
        };
        errdefer _ = linux.close(timer_fd);

        const set_rc = linux.timerfd_settime(timer_fd, .{}, &timer_spec, null);
        switch (linux.errno(set_rc)) {
            .SUCCESS => {},
            .INVAL => return error.InvalidTimeout,
            .NOMEM => return error.SystemResources,
            else => return error.Unexpected,
        }

        const token = try self.attachSlotAssumeCapacity(timer_fd, linux.EPOLL.IN, .{
            .timer = .{
                .one_shot = interval_ms == 0,
                .cb = cb,
                .ctx = ctx,
            },
        });
        return token.toHandle(TimerHandle);
    }

    pub fn cancelTimer(self: *EventLoop, handle: TimerHandle) void {
        const token = Token.fromHandle(handle);
        const slot = self.getValidSlot(token) orelse return;
        if (slot.kind != .timer) return;
        self.detachAndReleaseSlot(token.index, true);
    }

    pub fn onSignal(self: *EventLoop, sig: Signal, cb: SignalCallback, ctx: ?*anyopaque) !void {
        const linux_sig = switch (sig) {
            .int => linux.SIG.INT,
            .term => linux.SIG.TERM,
            .hup => linux.SIG.HUP,
            .chld => linux.SIG.CHLD,
        };

        if (!linux.sigismember(&self.signal_state.blocked_sigset, linux_sig)) {
            if (self.signal_state.signal_fd == null) {
                try self.reserveSlot();
            }

            var single_set = linux.sigemptyset();
            linux.sigaddset(&single_set, linux_sig);

            var combined_set = self.signal_state.blocked_sigset;
            linux.sigaddset(&combined_set, linux_sig);

            const mask_rc = linux.sigprocmask(linux.SIG.BLOCK, &single_set, null);
            if (linux.errno(mask_rc) != .SUCCESS) return error.Unexpected;
            errdefer _ = linux.sigprocmask(linux.SIG.UNBLOCK, &single_set, null);

            if (self.signal_state.signal_fd) |existing_fd| {
                const sfd_rc = linux.signalfd(existing_fd, &combined_set, linux.SFD.CLOEXEC | linux.SFD.NONBLOCK);
                switch (linux.errno(sfd_rc)) {
                    .SUCCESS => {},
                    .BADF => return error.BadFileDescriptor,
                    .NOMEM => return error.OutOfMemory,
                    else => return error.Unexpected,
                }
            } else {
                const sfd_rc = linux.signalfd(-1, &combined_set, linux.SFD.CLOEXEC | linux.SFD.NONBLOCK);
                const signal_fd: linux.fd_t = switch (linux.errno(sfd_rc)) {
                    .SUCCESS => @intCast(sfd_rc),
                    .MFILE => return error.ProcessFdQuotaExceeded,
                    .NFILE => return error.SystemFdQuotaExceeded,
                    .NOMEM => return error.OutOfMemory,
                    else => return error.Unexpected,
                };
                errdefer _ = linux.close(signal_fd);

                _ = try self.attachSlotAssumeCapacity(signal_fd, linux.EPOLL.IN, .signal);
                self.signal_state.signal_fd = signal_fd;
            }

            self.signal_state.blocked_sigset = combined_set;
        }

        self.signal_state.signal_handlers[@backingInt(sig)] = .{
            .cb = cb,
            .ctx = ctx,
        };
    }

    pub fn addBeforeSleep(self: *EventLoop, cb: HookCallback, ctx: ?*anyopaque) !HookHandle {
        const hs = &self.hook_state;
        if (hs.free_hooks.items.len == 0) {
            try hs.hooks.ensureUnusedCapacity(self.allocator, 1);
            try hs.free_hooks.ensureTotalCapacity(self.allocator, hs.hooks.items.len + 1);
        }
        try hs.hook_order.ensureUnusedCapacity(self.allocator, 1);
        try hs.hook_scratch.ensureTotalCapacity(self.allocator, hs.hook_order.items.len + 1);

        const hook_index: u32 = if (hs.free_hooks.pop()) |idx| idx else blk: {
            const idx: u32 = @intCast(hs.hooks.items.len);
            hs.hooks.appendAssumeCapacity(.{
                .occupied = false,
                .generation = 1,
                .cb = cb,
                .ctx = ctx,
            });
            break :blk idx;
        };

        const hook = &hs.hooks.items[hook_index];
        hook.occupied = true;
        hook.cb = cb;
        hook.ctx = ctx;

        const token = Token{ .index = hook_index, .generation = hook.generation };
        const handle = token.toHandle(HookHandle);
        hs.hook_order.appendAssumeCapacity(handle);
        return handle;
    }

    pub fn removeBeforeSleep(self: *EventLoop, handle: HookHandle) void {
        const hs = &self.hook_state;
        const token = Token.fromHandle(handle);
        if (token.index >= hs.hooks.items.len) return;

        const hook = &hs.hooks.items[token.index];
        if (!hook.occupied or hook.generation != token.generation) return;

        hook.occupied = false;
        hook.generation = nextGeneration(hook.generation);
        hs.free_hooks.appendAssumeCapacity(token.index);

        for (hs.hook_order.items, 0..) |queued, i| {
            if (queued == handle) {
                _ = hs.hook_order.orderedRemove(i);
                break;
            }
        }
    }

    pub fn step(self: *EventLoop, timeout_ms: ?u32) !void {
        if (!self.running) {
            self.stop_requested = false;
        }

        self.runBeforeSleepHooks();
        if (self.stop_requested) return;

        var events: [64]linux.epoll_event = undefined;
        const ready_count = try self.waitForEvents(&events, timeout_ms);

        for (events[0..ready_count]) |ev| {
            const token = Token.unpack(ev.data.u64);
            const slot = self.getValidSlot(token) orelse continue;
            const fd = slot.fd;

            switch (slot.kind) {
                .user_io => |io| {
                    const out = IoEvents{
                        .readable = (ev.events & linux.EPOLL.IN != 0) and io.requested_mask.readable,
                        .writable = (ev.events & linux.EPOLL.OUT != 0) and io.requested_mask.writable,
                        .hangup = (ev.events & linux.EPOLL.HUP != 0),
                        .err = (ev.events & linux.EPOLL.ERR != 0),
                    };
                    if (out.readable or out.writable or out.hangup or out.err) {
                        io.cb(io.ctx, fd, out);
                    }
                },
                .timer => |timer| {
                    self.dispatchTimer(token.index, fd, timer.one_shot, timer.cb, timer.ctx);
                },
                .signal => {
                    self.dispatchSignals(token, fd);
                },
            }
        }
    }

    pub fn run(self: *EventLoop) !void {
        if (self.running) return error.AlreadyRunning;
        self.running = true;
        self.stop_requested = false;
        defer self.running = false;

        while (!self.stop_requested) {
            try self.step(null);
        }
    }

    pub fn stop(self: *EventLoop) void {
        self.stop_requested = true;
    }

    fn reserveSlot(self: *EventLoop) !void {
        if (self.free_slots.items.len == 0) {
            try self.slots.ensureUnusedCapacity(self.allocator, 1);
            try self.free_slots.ensureTotalCapacity(self.allocator, self.slots.items.len + 1);
        }
    }

    fn attachSlotAssumeCapacity(self: *EventLoop, fd: linux.fd_t, events: u32, kind: SlotKind) !Token {
        const slot_index: u32 = if (self.free_slots.pop()) |idx| idx else blk: {
            const idx: u32 = @intCast(self.slots.items.len);
            self.slots.appendAssumeCapacity(.{
                .occupied = false,
                .generation = 1,
                .fd = -1,
                .kind = .signal,
            });
            break :blk idx;
        };
        errdefer self.free_slots.appendAssumeCapacity(slot_index);

        const slot = &self.slots.items[slot_index];
        const token = Token{ .index = slot_index, .generation = slot.generation };

        var ev = linux.epoll_event{
            .events = events,
            .data = .{ .u64 = token.pack() },
        };
        try epollCtl(self.epoll_fd, linux.EPOLL.CTL_ADD, fd, &ev);

        slot.occupied = true;
        slot.fd = fd;
        slot.kind = kind;
        return token;
    }

    fn getValidSlot(self: *EventLoop, token: Token) ?*SlotRecord {
        if (token.index >= self.slots.items.len) return null;
        const slot = &self.slots.items[token.index];
        if (!slot.occupied or slot.generation != token.generation) return null;
        return slot;
    }

    fn detachAndReleaseSlot(self: *EventLoop, index: u32, close_fd: bool) void {
        const slot = &self.slots.items[index];
        _ = linux.epoll_ctl(self.epoll_fd, linux.EPOLL.CTL_DEL, slot.fd, null);
        if (close_fd) {
            _ = linux.close(slot.fd);
        }
        slot.occupied = false;
        slot.generation = nextGeneration(slot.generation);
        self.free_slots.appendAssumeCapacity(index);
    }

    fn runBeforeSleepHooks(self: *EventLoop) void {
        const hs = &self.hook_state;
        const snapshot_len = hs.hook_order.items.len;
        if (snapshot_len == 0) return;

        hs.hook_scratch.clearRetainingCapacity();
        hs.hook_scratch.appendSliceAssumeCapacity(hs.hook_order.items);

        var i: usize = 0;
        while (i < snapshot_len) : (i += 1) {
            const token = Token.fromHandle(self.hook_state.hook_scratch.items[i]);
            if (token.index >= self.hook_state.hooks.items.len) continue;
            const hook = self.hook_state.hooks.items[token.index];
            if (!hook.occupied or hook.generation != token.generation) continue;
            hook.cb(hook.ctx);
        }
    }

    fn waitForEvents(self: *EventLoop, events: *[64]linux.epoll_event, timeout_ms: ?u32) !usize {
        const deadline_ns: ?u64 = if (timeout_ms) |ms|
            if (ms == 0) null else (try monotonicNs()) + @as(u64, ms) * 1_000_000
        else
            null;

        var first_attempt = true;
        while (true) {
            const wait_ms: i32 = if (timeout_ms) |ms| blk: {
                if (ms == 0) break :blk 0;
                const rem_ms: u64 = if (first_attempt)
                    ms
                else rem: {
                    const now = try monotonicNs();
                    const dl = deadline_ns.?;
                    if (now >= dl) break :rem 0;
                    break :rem (dl - now + 999_999) / 1_000_000;
                };
                break :blk @intCast(@min(rem_ms, @as(u64, std.math.maxInt(i32))));
            } else -1;

            first_attempt = false;

            const rc = linux.epoll_pwait(self.epoll_fd, events, events.len, wait_ms, null);
            switch (linux.errno(rc)) {
                .SUCCESS => return rc,
                .INTR => continue,
                .BADF, .INVAL => return error.BadFileDescriptor,
                else => return error.Unexpected,
            }
        }
    }

    fn dispatchTimer(self: *EventLoop, index: u32, fd: linux.fd_t, one_shot: bool, cb: TimerCallback, ctx: ?*anyopaque) void {
        var expirations: u64 = 0;
        while (true) {
            const rc = linux.read(fd, std.mem.asBytes(&expirations).ptr, @sizeOf(u64));
            switch (linux.errno(rc)) {
                .SUCCESS => break,
                .INTR => continue,
                .AGAIN => return,
                else => return,
            }
        }
        if (one_shot) {
            self.detachAndReleaseSlot(index, true);
        }
        cb(ctx);
    }

    fn dispatchSignals(self: *EventLoop, token: Token, fd: linux.fd_t) void {
        while (self.getValidSlot(token) != null) {
            var info: linux.signalfd_siginfo = undefined;
            const rc = linux.read(fd, std.mem.asBytes(&info).ptr, @sizeOf(linux.signalfd_siginfo));
            switch (linux.errno(rc)) {
                .SUCCESS => {},
                .INTR => continue,
                .AGAIN => break,
                else => break,
            }

            const signo = sigToU32(info.signo);
            const mapped: Signal = if (signo == comptime sigToU32(linux.SIG.INT))
                .int
            else if (signo == comptime sigToU32(linux.SIG.TERM))
                .term
            else if (signo == comptime sigToU32(linux.SIG.HUP))
                .hup
            else if (signo == comptime sigToU32(linux.SIG.CHLD))
                .chld
            else
                continue;

            if (self.signal_state.signal_handlers[@backingInt(mapped)]) |handler| {
                handler.cb(handler.ctx, mapped);
            }
        }
    }
};
