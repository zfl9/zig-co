// A leaf that suspends and returns an aggregate: the composite leaves through `ret_ptr` and
// comes back as `ret_load`, so the result travels as a stored value instead of a bare `ret`
// operand. Found by the shape matrix (tail-return profile, arr4/struct2/union-tag all reject).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = [4]u8;
    pub const ResumeArg = struct {};
};
// The leaf suspends and returns an aggregate. Both pseudo-instructions must lower (the leaf's @yield and
// the compositor's z_call), and the aggregate itself is not the blocker elsewhere.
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
