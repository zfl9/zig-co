const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The shared-argument shape with a plain register definition (the spill road) instead of a
// value container: both roads sync a call site's plan copy, so both must relink only the call site
// they rewrote. The second call site's setup read the first call site's load here too (the
// dangling-operand road), so this pins the spill side of the same rule. Expect 6.
z_fn child(v: u32) u32 {
    _ = @yield();
    return v;
}

z_fn worker(c: bool) u32 {
    const x: u32 = (if (c) @as(u32, 1) else @as(u32, 2)) * 3;
    const a = z_call child(x);
    const b = z_call child(x);
    return a + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(bool, true)});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.SnapshotViolation;
}
