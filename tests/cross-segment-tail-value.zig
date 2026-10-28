// Boundary nail: a non-void task whose tail return consumes a value computed after the first
// suspend. The value's only other use is the second call site's argument, which the call site
// setup serves directly, so the tail needs the value's spill slot.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}

z_fn worker(n: u32) u32 {
    _ = z_call leaf(n);
    const w = n + 10;
    _ = z_call leaf(w);
    return w;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 5)});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 15) return error.Want15;
}
