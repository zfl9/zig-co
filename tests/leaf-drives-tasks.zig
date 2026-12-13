const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

// Two suspensions, and the resume arg is a value that has to survive each of them.
zfn callee(base: u32) u32 {
    var n: u32 = base;
    n += @yield();
    n += @yield();
    return n;
}

// Cancellation is cooperative: the runtime sets the flag and re-drives, the zfn senses it and
// returns early, and only then does the finale become `.canceled`.
zfn sleeper() u32 {
    _ = @yield();
    if (@task().canceling) return 0;
    return 1;
}

// A leaf by the front-end gate (has @yield, no zcall) that also drives another task. The spec
// allows @spawn/@resume/@cancel anywhere, and the drive layer does not care which kind of body
// issued it: the spawn writes the target zfn's lowered address into the task head, so the resume
// that follows reads it from there rather than from any route-specific state.
zfn supervisor(mode: u32) u32 {
    const alloc = std.heap.page_allocator;
    if (mode == 0) {
        const t = @spawn(alloc, callee, .{10}) catch return 90;
        defer t.free(alloc);
        const a = @yield(); // the task handle stays live across this suspension
        @resume(t, 5); // task: 15, suspends again
        const b = @yield();
        @resume(t, 7); // task: 22, done
        return switch (t.state) {
            .done => |r| r + a + b,
            else => 91,
        };
    }
    const t = @spawn(alloc, sleeper, .{}) catch return 90;
    defer t.free(alloc);
    const a = @yield();
    // The task is parked at its yield, so the cancel re-drives it and it observes the flag.
    @cancel(t, 0);
    return switch (t.state) {
        .canceled => a + 7,
        else => 92,
    };
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    { // resume path: two resumes from a leaf body, both task values observed
        const t = try @spawn(alloc, supervisor, .{@as(u32, 0)});
        defer t.free(alloc);
        if (t.state != .yielded) return error.WantYieldedFirst;
        @resume(t, 1);
        while (t.state == .yielded) @resume(t, 2);
        const got = switch (t.state) {
            .done => |r| r,
            else => return error.WantDoneResume,
        };
        // 22 from the task plus the two resume args this supervisor took.
        if (got != 25) return error.Want25;
    }
    { // cancel path: a leaf body cancels a suspended task and reads the finale
        const t = try @spawn(alloc, supervisor, .{@as(u32, 1)});
        defer t.free(alloc);
        if (t.state != .yielded) return error.WantYieldedCancel;
        @resume(t, 1);
        const got = switch (t.state) {
            .done => |r| r,
            else => return error.WantDoneCancel,
        };
        if (got != 8) return error.Want8;
    }
    std.debug.print("ok: a leaf body drives other tasks\n", .{});
}
