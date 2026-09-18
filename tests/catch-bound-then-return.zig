const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = error{ErrA}!u32;
    pub const ResumeArg = struct {};
};
z_fn child(v: u32) error{ErrA}!u32 {
    _ = @yield();
    return v * 10;
}
// The catch result is bound to a const and then returned. This is the shape the catch-join
// work landed: it lowers even though the station result is an error union, and the fallback is
// a constant. Its sibling -- catching directly in the tail expression, `return z_call c() catch 0;`
// -- is a distinct shape that still rejects (shape matrix case catch-const--err-u32), so the two
// are pinned apart on purpose.
z_fn worker(flag: bool) error{ErrA}!u32 {
    _ = flag;
    const bound = z_call child(1) catch 0;
    return bound;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{true});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done) |value| {
        if (value != 10) return error.WantDone10;
    } else |_| {
        return error.WantOk;
    }
}
