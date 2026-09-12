const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// 2026-09-12 bisection (probes, deleted): `.arg` / constant call args pass (green
// zcall-nested uses constants; a 3-level all-.arg chain passes), while ANY computed
// arg fails -- `z_call callee(k + 1)` with k a param, `callee(k * 1)`, and an arg folded
// from a previous station's result. So the gap is the station-arg admission for
// non-.arg/non-constant operands, not nesting depth.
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
