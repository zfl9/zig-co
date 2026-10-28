const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = ?u32;
    pub const ResumeArg = struct {};
};
z_fn callee() u32 {
    _ = @yield();
    return 7;
}
// Post-call-site early return: the call site's pseudo-instruction feeds the container predicate, so its use
// point sits in the early-return predicate chain -- a spliced part of the call-site segment
// (emitSegFlow re-emits that chain at the container position), not a top-level segment
// member. Both roads are driven: the fallthrough (root) and the taken early exit (early).
// Pre-call-site early return is the leaf-side sibling (bnd-early-ret).
z_fn root() ?u32 {
    const v = z_call callee();
    if (v != 7) return null;
    return v;
}
z_fn early() ?u32 {
    const v = z_call callee();
    if (v == 7) return null;
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r = try @spawn(a, root, .{});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 7) return error.Want7;
    const e = try @spawn(a, early, .{});
    while (e.state == .yielded) @resume(e, .{});
    if (e.state.done != null) return error.WantNull;
}
