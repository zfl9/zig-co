const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{ErrA}!u32;
    pub const ResumeArg = struct {};
};
zfn callee(v: u32) error{ErrA}!u32 {
    _ = @yield();
    return v * 10;
}
// The catch result is bound to a const and then returned. This is the shape the catch-join
// work landed: it lowers even though the call result is an error union, and the fallback is
// a constant. Its sibling -- catching directly in the tail expression, `return zcall c() catch 0;`
// -- is a distinct shape that still rejects (shape matrix case catch-const--err-u32), so the two
// are pinned apart on purpose.
zfn worker(flag: bool) error{ErrA}!u32 {
    _ = flag;
    const bound = zcall callee(1) catch 0;
    return bound;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{true});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done) |value| {
        if (value != 10) return error.WantDone10;
    } else |_| {
        return error.WantOk;
    }
}
