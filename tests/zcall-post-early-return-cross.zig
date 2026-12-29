const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = ?u32;
    pub const ResumeArg = void;
};
zfn callee() u32 {
    @yield();
    return 7;
}
// Post-call-site early return: the call result feeds the container predicate, so its use point
// sits in the early-return predicate chain (re-emitted at the container position). Both paths are
// driven: the fallthrough (`root`) and the taken early exit (`early`). Pre-call-site early return
// is covered by `tests/early-return.zig`.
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
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, root, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 7) return error.Want7;
    const e = try @spawn(a, early, .{});
    defer e.free(a);
    while (e.state == .yielded) @resume(e, {});
    if (e.state.done != null) return error.WantNull;
}
