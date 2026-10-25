const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Timing probe: 400 arms sharing one condition in one z_fn body (801 AIR bodies, two
// definitions). This is the shape the width axis of the lowering cost shows up in: the arms
// are no deeper than two bodies, so what it measures is work that scales with body count.
// Compile-heavy by design; select it with `run-probe.sh perf-`.
z_fn capped(x0: u32) u32 {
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
    const rt = try @spawn(gpa.allocator(), capped, .{7});
    while (rt.state == .yielded) @resume(rt, .{});
    std.debug.print("ok {d}\n", .{rt.state.done});
}
