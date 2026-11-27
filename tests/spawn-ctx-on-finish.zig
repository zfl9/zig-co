// on_finish terminal hook: runs once per route into a final state, after the final tag
// is committed, and never on `.yielded`. Covers spawn first-drive to `.done`, drive to
// `.done` (hook observes the committed result), drive to `.canceled`, and coexistence
// with `init` (constructor still builds ctx first).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    start: u32 = 0,
    pub const Result = u32;
    pub const ResumeArg = struct {};
    pub fn init(self: *@This(), start: u32) void {
        self.start = start;
    }
    pub fn on_finish(self: *@This(), task: *@Task()) void {
        finish_calls += 1;
        // The final tag is committed before the hook runs: anything else means the
        // framework touched the task too early (or the hook ran off-route).
        switch (task.state) {
            .done => |rv| {
                if (rv != self.start + 1) @panic("hook saw uncommitted result");
            },
            .canceled => {
                if (!expect_cancel) @panic("unexpected cancel hook");
            },
            else => @panic("hook ran before final tag committed"),
        }
    }
};

var finish_calls: u32 = 0;
var expect_cancel: bool = false;

zfn maybe_quick() u32 {
    if (@task().ctx.start == 0) _ = @yield();
    return @task().ctx.start + 1;
}

zfn worker() u32 {
    _ = @yield();
    return @task().ctx.start + 1;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();

    // Spawn first-drive straight to `.done`: hook runs synchronously inside `@spawn`.
    const q = try @spawn(gpa, maybe_quick, .{}, .{6});
    defer q.free(gpa);
    switch (q.state) {
        .done => |rv| if (rv != 7) return error.BadSpawnResult,
        else => return error.SpawnNotDone,
    }
    if (finish_calls != 1) return error.SpawnHookMissing;

    // Drive to `.yielded`: hook must not run off-route.
    const t = try @spawn(gpa, worker, .{}, .{41});
    defer t.free(gpa);
    if (t.state != .yielded) return error.NotYielded;
    if (finish_calls != 1) return error.HookRanOnYield;

    // Drive to `.done`: hook runs once, observing the committed result.
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |rv| if (rv != 42) return error.BadResult,
        else => return error.NotDone,
    }
    if (finish_calls != 2) return error.HookCountWrong;

    // Cancel route: flag, drive to `.canceled`, hook runs on the cancel finale.
    const c = try @spawn(gpa, worker, .{}, .{7});
    defer c.free(gpa);
    expect_cancel = true;
    @cancel(c, .{});
    while (c.state == .yielded) @resume(c, .{});
    if (c.state != .canceled) return error.NotCanceled;
    if (finish_calls != 3) return error.CancelHookMissing;
}
