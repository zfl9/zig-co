const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// ordinary callback across a suspend
// Inside a zfn, const cb = S.f is bound, then @yield, then a call; verifies function pointers and
// container methods across segments through a frame slot.
const S = struct {
    fn add(a: u32, b: u32) u32 {
        return a + b;
    }
};
zfn worker() u32 {
    const cb = S.add;
    const x: u32 = 3;
    _ = @yield();
    return cb(x, 4);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), worker, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 7) return error.CallbackCrossFail;
}
