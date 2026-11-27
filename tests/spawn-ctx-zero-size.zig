// Zero-sized ctx with an over-aligned zero-width field: both hooks still run, and the field's
// declared alignment reaches the task head. `init` can only observe (an empty field has an address
// but no bytes to write); `on_finish` reads the committed terminal state like any other size.
// Neither hook is silently skipped, and the ctx address is still aligned after the suspension.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
    pad: [0]u8 align(64) = .{},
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
    if (@sizeOf(ZTaskContext) != 0) @compileError("this test must stay zero-sized");
    if (@alignOf(ZTaskContext) != 64) @compileError("this test must keep the ctx over-aligned");
}

var init_calls: u32 = 0;
var finish_calls: u32 = 0;

zfn worker() u32 {
    const ctx_addr = @intFromPtr(&@task().ctx);
    if (ctx_addr % 64 != 0) return 0xdead;
    _ = @yield();
    if (@intFromPtr(&@task().ctx) != ctx_addr) return 0xdead;
    _ = @task().ctx.pad;
    return 42;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const t = try @spawn(gpa, worker, .{}, .{});
    defer t.free(gpa);
    if (t.alloc_align != 64) return error.BadAllocAlign;
    if (@intFromPtr(t) % 64 != 0) return error.BadTaskAlignment;
    if (init_calls != 1) return error.InitSkippedOnZeroSize;
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |rv| if (rv != 42) return error.BadResult,
        else => return error.NotDone,
    }
    if (finish_calls != 1) return error.HookSkippedOnZeroSize;
}
