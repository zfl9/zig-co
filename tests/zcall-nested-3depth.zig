const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Computed z_call args: the pass re-emits the station from the station table, so argument
// sources must stay in the flow -- Sema keeps the argument-evaluation prefix and cuts only
// the inner actor call itself (bisection 2026-09-12: .arg/constant args were the only
// expressible kind while the whole interval was dropped).
// Nested z_call depth 3 -- a->b->c, a three-level cross-segment result chain
z_fn c(v: u32) u32 {
    _ = @yield();
    return v * 3;
}
z_fn b(v: u32) u32 {
    const x = z_call c(v + 1);
    return x + 1;
}
z_fn a(v: u32) u32 {
    const x = z_call b(v + 1);
    return x + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, a, .{@as(u32, 1)});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 11) return error.Want11;
}
