// User-space reference counting over `userdata` (the spec's recommended translation of
// C++ `z_Task::ref_count = 2`; the framework builds in no refcount field because Zig has
// no destructors). One share belongs to the execution flow, one to the creator: `on_finish`
// releases the flow's at terminal state, the owner releases its own, and whoever drops to
// zero frees (the drop site holds the allocator; an arena would travel in `userdata` the
// same way). The fire-and-forget `launch` wrapper drops the creator's share up front, so
// the terminal hook's drop reaches zero and frees inside the hook -- sound only because
// the framework never touches the task after the hook (asserted by the pass itself); this
// test is a live-fire exercise of that guarantee, and the general-purpose allocator's
// clean bill is the oracle that each task freed exactly once.
const std = @import("std");

pub const ztask_traits = struct {
    refs: u32,
    allocator: std.mem.Allocator,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This(), allocator: std.mem.Allocator) void {
        self.* = .{ .refs = 2, .allocator = allocator };
    }

    pub fn on_finish(self: *@This(), task: *@Task()) void {
        self.refs -= 1;
        if (self.refs == 0) task.free(self.allocator);
    }
};

z_fn owned_job() u32 {
    _ = @yield();
    return 11;
}

z_fn detached_job() u32 {
    _ = @yield();
    return 3;
}

// User-space fire-and-forget: abandon ownership right after spawning. The single drive
// below is exact -- this actor yields exactly once, so no state is read after the terminal
// drive (a real executor would own that loop together with the no-touch discipline).
fn launch(allocator: std.mem.Allocator) !void {
    const t = try @spawn(allocator, detached_job, .{}, .{allocator});
    t.userdata.refs -= 1;
    // The handle is never named again after this drive: the hook freed it.
    @resume(t, .{});
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();

    const t = try @spawn(gpa, owned_job, .{}, .{gpa});
    if (t.userdata.refs != 2) return error.FlowShareMissing;
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |rv| if (rv != 11) return error.WrongResult,
        else => return error.OwnedNotDone,
    }
    // The terminal hook ran before the driver observed `.done` and released the flow's
    // share; only the creator's is left, and the task is still alive to say so.
    if (t.userdata.refs != 1) return error.HookDidNotDropFlowShare;
    t.userdata.refs -= 1;
    t.free(gpa);

    try launch(gpa);

    if (gpa_state.deinit() == .leak) return error.Leaked;
}
