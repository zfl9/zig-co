// User-space reference counting over `ctx` (the spec's recommended translation of
// C++ `z_Task::ref_count = 2`; the framework builds in no refcount field because Zig has
// no destructors). The counting surface is two user-side methods: `ref` takes a share,
// `unref` releases one and frees at zero. `on_finish` is just the flow's `unref` -- the
// framework guarantees it runs at terminal state and never touches the task afterwards,
// so freeing inside the hook (or inside any `unref` that reaches zero) is sound. Owners
// pair each share with a `defer`, which is the user-space answer to C++ `z_Ref` RAII.
// The fire-and-forget `launch` wrapper drops the creator's share up front, so the hook's
// `unref` reaches zero and frees in-hook; the handle is never named again afterwards.
// The general-purpose allocator's clean bill is the evidence that every task freed exactly
// once.
const std = @import("std");

pub const ZTaskContext = struct {
    refs: u32,
    allocator: std.mem.Allocator,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This(), allocator: std.mem.Allocator) void {
        self.* = .{ .refs = 2, .allocator = allocator };
    }

    /// Take one share (an additional owner appears).
    pub fn ref(self: *@This()) void {
        self.refs += 1;
    }

    /// Release one share; the drop that reaches zero frees. Takes the task because only
    /// a `*@Task()` can be freed -- a method without it could count but never reclaim,
    /// which is why the framework hands a task to `on_finish`.
    pub fn unref(self: *@This(), task: *@Task()) void {
        self.refs -= 1;
        if (self.refs == 0) task.free(self.allocator);
    }

    pub fn on_finish(self: *@This(), task: *@Task()) void {
        // The execution flow's share ends at terminal state: just its `unref`.
        self.unref(task);
    }
};

var parent_ok: bool = false;

z_fn owned_job() u32 {
    const t = @task();
    // Only `&ctx` in hand: the head carries the payload inline, so the outer task pointer is
    // recoverable exactly. This is how code holding just a ctx pointer -- e.g. a callback --
    // reaches the task without the framework handing it over. The read-only view is enough: the
    // helper discards the const because a live task's context is always mutable.
    const Task = @TypeOf(t.*);
    const ctx_view: *const @TypeOf(t.ctx) = &t.ctx;
    const recovered = Task.fromCtx(ctx_view);
    parent_ok = recovered == t and Task.fromCtx(&t.ctx) == t;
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
    t.ctx.unref(t);
    // The handle is never named again after this drive: the hook freed it.
    @resume(t, .{});
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();

    // A block scope pairs each share with a `defer`: the releases run at the block's
    // exit (watcher-first, creator-last), before the allocator is checked below.
    {
        const t = try @spawn(gpa, owned_job, .{}, .{gpa});
        if (t.ctx.refs != 2) return error.FlowShareMissing;
        // A second owner appears and pairs its share with a `defer`; the creator's own
        // share is the outer `defer`.
        defer t.ctx.unref(t);
        t.ctx.ref();
        defer t.ctx.unref(t);
        while (t.state == .yielded) @resume(t, .{});
        switch (t.state) {
            .done => |rv| if (rv != 11) return error.WrongResult,
            else => return error.OwnedNotDone,
        }
        if (!parent_ok) return error.FieldParentPtrMismatch;
        // The terminal hook ran before the driver observed `.done` and released exactly
        // one share (the flow's); the watcher and the creator still hold theirs, and the
        // task is still alive to say so.
        if (t.ctx.refs != 2) return error.HookDidNotDropFlowShare;
    }

    try launch(gpa);

    if (gpa_state.deinit() == .leak) return error.Leaked;
}
