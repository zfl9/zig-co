// Zero-sized userdata: both hooks still run. `init` can only observe (an empty field has
// an address but no bytes to write); `on_finish` reads the committed terminal state like
// any other size. Neither hook is silently skipped.
const std = @import("std");

pub const ztask_traits = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
    pub fn init(self: *@This()) void {
        _ = self;
        init_calls += 1;
    }
    pub fn on_finish(self: *@This(), task: *@Task()) void {
        _ = self;
        switch (task.state) {
            .done => |rv| if (rv != 42) @panic("hook saw uncommitted result"),
            else => @panic("hook ran before final tag committed"),
        }
        finish_calls += 1;
    }
};

comptime {
    if (@sizeOf(ztask_traits) != 0) @compileError("this test must stay zero-sized");
}

var init_calls: u32 = 0;
var finish_calls: u32 = 0;

z_fn actor() u32 {
    _ = @yield();
    return 42;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const t = try @spawn(gpa, actor, .{}, .{});
    if (init_calls != 1) return error.InitSkippedOnZeroSize;
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |rv| if (rv != 42) return error.BadResult,
        else => return error.NotDone,
    }
    if (finish_calls != 1) return error.HookSkippedOnZeroSize;
}
