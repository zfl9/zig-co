const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 { _ = @yield(); return v; }
const Counter = struct {
    n: u32 = 0,
    fn bump(self: *Counter, x: u32) u32 { self.n += x; return self.n; }
};
// NOTE: single-z_call form (mix): the receiver still crosses leaf's suspension,
// which is the bound_arg refresh shape under test.
z_fn worker() u32 {
    var c = Counter{};
    _ = c.bump(z_call leaf(5));
    return c.bump(2);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 7) return error.Want7;
}
