const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Boundary: two z_calls in a single expression (const x = z_call f(1) + z_call g(2))
z_fn f(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
z_fn g(v: u32) u32 {
    _ = @yield();
    return v + 100;
}
z_fn worker() u32 {
    const x = z_call f(1) + z_call g(2);
    _ = @yield();
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Three suspensions; drive exactly to completion (signals are gone).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 112) return error.ValueMismatch;
}
