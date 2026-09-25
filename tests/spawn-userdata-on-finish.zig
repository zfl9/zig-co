// on_finish terminal hook: runs once per route into a final state, after the final tag
// is committed, and never on `.yielded`. Covers spawn first-drive to `.done`, drive to
// `.done` (hook observes the committed result), drive to `.canceled`, and coexistence
// with `init` (constructor still builds userdata first).
const std = @import("std");

pub const ztask_traits = struct {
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

z_fn maybe_quick() u32 {
    if (@task().userdata.start == 0) _ = @yield();
    return @task().userdata.start + 1;
}

z_fn actor() u32 {
    _ = @yield();
    return @task().userdata.start + 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();

    // Spawn first-drive straight to `.done`: hook runs synchronously inside `@spawn`.
    const q = try @spawn(gpa, maybe_quick, .{}, .{6});
    switch (q.state) {
        .done => |rv| if (rv != 7) return error.BadSpawnResult,
        else => return error.SpawnNotDone,
    }
    if (finish_calls != 1) return error.SpawnHookMissing;

    // Drive to `.yielded`: hook must not run off-route.
    const t = try @spawn(gpa, actor, .{}, .{41});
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
    const c = try @spawn(gpa, actor, .{}, .{7});
    expect_cancel = true;
    @cancel(c, .{});
    while (c.state == .yielded) @resume(c, .{});
    if (c.state != .canceled) return error.NotCanceled;
    if (finish_calls != 3) return error.CancelHookMissing;
}
