const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The emitted entry dispatch carries one arm per suspend point, so the suspend point count is a shape the pass
// has to lower, not a work bound it may decline on. This body has 1100 of them, past the 1024-body
// cap the self-check used to impose (every dispatch arm is one body in the emitted body's tree);
// the cap declined the program with `z pass could not lower z_yield: emit_shape`, which is why the
// cap is gone rather than raised. `inline for` is only here to keep the shape one line wide: the
// unrolled iterations are separate `z_yield` instructions, hence separate suspend points.
z_fn many_suspend_points(x0: u32) u32 {
    @setEvalBranchQuota(4000);
    var x = x0;
    inline for (0..1100) |_| {
        _ = @yield();
    }
    x +%= 1;
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, many_suspend_points, .{7});
    while (root.state == .yielded) {
        @resume(root, .{});
    }
    std.debug.print("done={d}\n", .{root.state.done});
    if (root.state.done != 8) return error.ValueMismatch;
}
