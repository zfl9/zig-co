// The task pointer is read out of a struct field, so the driver cannot see the spawn
// expression at all: the zfn identity rides in the task value (the entry).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
const TaskPtr = *@Task();
zfn worker(v: u32) u32 {
    @yield();
    return v + 1;
}
const Holder = struct { t: TaskPtr };
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const h = Holder{ .t = try @spawn(a, worker, .{@as(u32, 41)}) };
    defer h.t.free(a);
    while (h.t.state == .yielded) @resume(h.t, {});
    if (h.t.state.done != 42) return error.Want42;
    std.debug.print("ok: resume through struct field\n", .{});
}
