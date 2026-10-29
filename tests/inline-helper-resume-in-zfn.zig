// Expect: link succeeds + RUN=0. A zfn drives a child through an `inline fn` helper: the
// helper's @resume pseudo-instructions land in the lowered zfn's AIR inside a `dbg_inline_block` body, so the
// drive expansion has to read that body slot and the survey has to keep lowering it like any
// other body.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn child(n: u32) u32 {
    _ = @yield();
    return n;
}

inline fn drive(task: anytype) u32 {
    while (task.state == .yielded) @resume(task, .{});
    return task.state.done;
}

zfn outer(alloc: std.mem.Allocator) u32 {
    const t = @spawn(alloc, child, .{5}) catch return 0;
    const got = drive(t);
    _ = @yield();
    return got;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, outer, .{alloc});
    while (t.state == .yielded) @resume(t, .{});
    std.debug.print("outer={d}\n", .{t.state.done});
    if (t.state.done != 5) return error.ValueMismatch;
}
