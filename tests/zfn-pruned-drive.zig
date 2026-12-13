const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

const off = false;

// A leaf that parks: driven by a zfn body whose own only z element is the pruned @yield below.
// @spawn, @resume and @cancel are synchronous drive primitives, not suspension points, so the
// supervisor and the canceller have no suspend point either; their first drive owns the child task
// and settles it before returning. Their frames are the pc plus the allocator parameter: a task
// handle is defined and read without an intervening suspension, so it needs no locals slot (and
// there is no child slot because the only call site is the expansion's own synchronous drive).
zfn leaf() u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        acc += @yield();
    }
    return acc;
}

zfn supervisor(alloc: std.mem.Allocator) u32 {
    const task = @spawn(alloc, leaf, .{}) catch return 0;
    defer task.free(alloc);
    var resumes: u32 = 0;
    while (task.state == .yielded) : (resumes += 1) {
        @resume(task, 10);
    }
    if (off) {
        @yield();
    }
    if (task.state != .done) return 1;
    return task.state.done + resumes;
}

zfn sleeper() u32 {
    _ = @yield();
    return 1;
}

zfn canceller(alloc: std.mem.Allocator) u32 {
    const task = @spawn(alloc, sleeper, .{}) catch return 0;
    defer task.free(alloc);
    if (off) {
        @yield();
    }
    if (task.state != .yielded) return 1;
    @cancel(task, 0);
    if (task.state != .canceled) return 2;
    return 3;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    {
        const t = try @spawn(alloc, supervisor, .{alloc});
        defer t.free(alloc);
        // The supervisor suspends nowhere itself, so the spawn's first drive settles the task.
        if (t.state != .done) return error.WantDoneAtSpawn;
        if (t.state.done != 33) return error.WantThirtyThree;
    }
    {
        const t = try @spawn(alloc, canceller, .{alloc});
        defer t.free(alloc);
        if (t.state != .done) return error.WantDoneCanceller;
        if (t.state.done != 3) return error.WantThree;
    }
}
