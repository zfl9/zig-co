// Expect: link succeeds + RUN=0. A zfn drives a callee through an `inline fn` helper: the
// helper's @resume z instructions land in the lowered zfn's AIR inside a `dbg_inline_block` body, so the
// drive expansion has to read that body slot and the body tree has to keep it like any other
// body.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn callee(n: u32) u32 {
    _ = @yield();
    return n;
}

inline fn drive(task: anytype) u32 {
    while (task.state == .yielded) @resume(task, .{});
    return task.state.done;
}

zfn outer(alloc: std.mem.Allocator) u32 {
    const t = @spawn(alloc, callee, .{5}) catch return 0;
    defer t.free(alloc);
    const got = drive(t);
    _ = @yield();
    return got;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, outer, .{alloc});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    std.debug.print("outer={d}\n", .{t.state.done});
    if (t.state.done != 5) return error.ValueMismatch;
}
