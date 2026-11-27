const std = @import("std");
const Heap = @import("lib/Heap.zig");

// The terminal hook is the framework's last touch of the task: it runs after the final tag is
// committed, on every route into a final state. Three arms cover the three routes: a finish
// observed by a resume, a finish inside the spawn's own first drive, and a cooperative cancel.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
    finished: u32 = 0,
    last_tag: u8 = 0,
    pub fn on_finish(self: *@This(), t: *@Task()) void {
        self.finished += 1;
        self.last_tag = switch (t.state) {
            .done => 1,
            .canceled => 2,
            else => 3,
        };
    }
};

const off = false;

zfn worker(n: u32) u32 {
    _ = @yield();
    return n;
}

// Completes during the spawn's first drive: the yield sits in a branch Sema prunes, so this body
// never parks and the hook has to run from the spawn site's terminal sequence.
zfn quick() u32 {
    if (off) _ = @yield();
    return 3;
}

zfn canceller() u32 {
    _ = @yield();
    if (@task().canceling) return 0;
    return 5;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    { // resume route
        const t = try @spawn(gpa, worker, .{@as(u32, 7)});
        defer t.free(gpa);
        while (t.state == .yielded) @resume(t, 1);
        const got = switch (t.state) {
            .done => |r| r,
            else => return error.WantDoneResume,
        };
        if (got != 7) return error.WantSeven;
        if (t.ctx.finished != 1) return error.HookNotRunOnceResume;
        if (t.ctx.last_tag != 1) return error.HookSawWrongTagResume;
    }
    { // spawn route
        const t = try @spawn(gpa, quick, .{});
        defer t.free(gpa);
        const got = switch (t.state) {
            .done => |r| r,
            else => return error.WantDoneSpawn,
        };
        if (got != 3) return error.WantThree;
        if (t.ctx.finished != 1) return error.HookNotRunOnceSpawn;
        if (t.ctx.last_tag != 1) return error.HookSawWrongTagSpawn;
    }
    { // cancel route: the finale is `.canceled`, and the hook sees that tag
        const t = try @spawn(gpa, canceller, .{});
        defer t.free(gpa);
        @cancel(t, 2);
        if (t.state != .canceled) return error.WantCanceled;
        if (t.ctx.finished != 1) return error.HookNotRunOnceCancel;
        if (t.ctx.last_tag != 2) return error.HookSawDoneOnCancel;
    }
    std.debug.print("ok: on_finish hook on all three final routes\n", .{});
}
