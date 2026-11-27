const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = ?u32;
    pub const ResumeArg = struct {};
};
zfn callee() u32 {
    _ = @yield();
    return 7;
}
// Post-call-site early return: the call site's z instruction feeds the container predicate, so its use
// point sits in the early-return predicate chain -- a spliced part of the call-site segment
// (emitSegFlow re-emits that chain at the container position), not a top-level segment
// member. Both paths are driven: the fallthrough (root) and the taken early exit (early).
// Pre-call-site early return is the leaf-side sibling (bnd-early-ret).
zfn root() ?u32 {
    const v = zcall callee();
    if (v != 7) return null;
    return v;
}
zfn early() ?u32 {
    const v = zcall callee();
    if (v == 7) return null;
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t = try @spawn(a, root, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 7) return error.Want7;
    const e = try @spawn(a, early, .{});
    defer e.free(a);
    while (e.state == .yielded) @resume(e, .{});
    if (e.state.done != null) return error.WantNull;
}
