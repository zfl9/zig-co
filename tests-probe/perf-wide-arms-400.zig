const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Timing probe: 400 arms sharing one condition in one zfn body (801 AIR bodies, two
// definitions). This is the shape the width axis of the lowering cost shows up in: the arms
// are no deeper than two bodies, so what it measures is work that scales with body count.
// Compile-heavy by design; select it with `run-probe.sh perf-`.
zfn capped(x0: u32) u32 {
    var x = x0;
    const c = x == 0;
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    if (c) {
        unreachable;
    }
    x +%= 1;
    _ = @yield();
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer {
        if (gpa.deinit() == .leak) @panic("leak");
    }
    const task = try @spawn(gpa.allocator(), capped, .{7});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    std.debug.print("ok {d}\n", .{task.state.done});
}
