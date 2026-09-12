const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = ?u32;
    pub const ResumeArg = struct {};
};
z_fn callee() u32 {
    _ = @yield();
    return 7;
}
// BOOKED GAP (2026-09-12, G3 z_call-marker NYI, post-station-early-return subfamily):
// an early return AFTER a z_call (post-station segment) leaves the marker unlowered
// (`TODO (LLVM): z_call marker reached codegen`). Bisection: pre-station early return
// is green (bnd-early-ret); single u32 call + plain-cond early return fails (this file).
// Same family: `try z_call f(...)` -- its error path is an early return after the
// station (probed separately: a pure compositor with one `try z_call` fails the same way).
// Discovered while restoring the opt/slice dual-path root; unrelated to slice_len/f64.
const std = @import("std");
z_fn root() ?u32 {
    const v = z_call callee();
    if (v != 7) return null;
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r = try @spawn(a, root, .{});
    while (r.state == .yielded) @resume(r, .{});
    if ((r.state.done orelse 0) != 7) return error.Want7;
}
