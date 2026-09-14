const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = [4]u8;
    pub const ResumeArg = struct {};
};
// The leaf suspends and returns an aggregate. Both markers must lower (the leaf's @yield and
// the compositor's z_call), and the aggregate itself is not the blocker elsewhere. Observed:
// the leaf's declaration line reports "z_yield marker reached codegen", so the leaf-side
// lowering stops before the marker. Found by the shape matrix (scenario tail-return, profile
// arr4/struct2/union-tag all reject, while slice/pointer/vector profiles pass).
z_fn leaf() [4]u8 {
    _ = @yield();
    return .{ 1, 2, 3, 4 };
}
z_fn worker() [4]u8 {
    return z_call leaf();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const value = rt.state.done;
    if (value[3] != 4) return error.ValueMismatch;
}
