const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Computed zcall args: the pass re-emits the call site from the call-site table, so argument
// sources must stay in the flow -- Sema keeps the argument-evaluation prefix and cuts only
// the inner zcall itself (bisection 2026-09-12: .arg/constant args were the only
// expressible kind while the whole interval was dropped).
// Nested zcall depth 3 -- a->b->c, a three-level cross-segment result chain
zfn c(v: u32) u32 {
    _ = @yield();
    return v * 3;
}
zfn b(v: u32) u32 {
    const x = zcall c(v + 1);
    return x + 1;
}
zfn a(v: u32) u32 {
    const x = zcall b(v + 1);
    return x + 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, a, .{@as(u32, 1)});
    defer r.free(alloc);
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 11) return error.Want11;
}
