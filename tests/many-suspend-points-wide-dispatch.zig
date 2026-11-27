const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The emitted entry dispatch carries one arm per suspend point, so the suspend point count is a shape the pass
// has to lower, not a work bound it may refuse on. This body has 1100 of them, past the 1024-body
// cap the self-check used to impose (every dispatch arm is one body in the emitted body's tree);
// the cap refused the program through a named body-walk origin, which is why the cap is gone rather
// than raised. `inline for` is only here to keep the shape one line wide: the
// unrolled iterations are separate `z_yield` instructions, hence separate suspend points.
//
// The rule this case pins is wider than this one cap: an internal capacity bound is not a work bound.
// A body's width costs the pass linear work it already owes, so reading a legal width as an
// unsupported shape turns a program the frontend accepted into a refusal. When a new bound does that,
// delete the bound or replace it with a rule about meaning, and add a case at the width that failed.
zfn many_suspend_points(x0: u32) u32 {
    @setEvalBranchQuota(4000);
    var x = x0;
    inline for (0..1100) |_| {
        _ = @yield();
    }
    x +%= 1;
    return x;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, many_suspend_points, .{7});
    defer root.free(alloc);
    while (root.state == .yielded) {
        @resume(root, .{});
    }
    std.debug.print("done={d}\n", .{root.state.done});
    if (root.state.done != 8) return error.ValueMismatch;
}
