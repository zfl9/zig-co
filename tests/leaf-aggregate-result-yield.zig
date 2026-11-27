// A leaf that suspends and returns an aggregate: the composite leaves through `ret_ptr` and
// comes back as `ret_load`, so the result travels as a stored value instead of a bare `ret`
// operand. Found by the shape matrix (tail-return profile, arr4/struct2/union-tag all reject).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = [4]u8;
    pub const ResumeArg = struct {};
};
// The leaf suspends and returns an aggregate. Both z instructions must lower (the leaf's @yield and
// the compositor's zcall), and the aggregate itself is not the blocker elsewhere.
zfn leaf() [4]u8 {
    _ = @yield();
    return .{ 1, 2, 3, 4 };
}
zfn worker() [4]u8 {
    return zcall leaf();
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    const value = task.state.done;
    if (value[3] != 4) return error.ValueMismatch;
}
