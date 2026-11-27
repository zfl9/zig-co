// Task handles may live in an array and be read with a loop variable. Several net cases keep their
// handles individually named with a NOTE saying array-stored handles do not lower, which the pass
// does not bear out; the constant-index case is already pinned by resume-task-in-array.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t0 = try @spawn(alloc, leaf, .{1});
    defer t0.free(alloc);
    const t1 = try @spawn(alloc, leaf, .{2});
    defer t1.free(alloc);
    const TaskPtr = @TypeOf(t0);
    const handles: [2]TaskPtr = .{ t0, t1 };
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 2) : (i += 1) {
        while (handles[i].state == .yielded) @resume(handles[i], .{});
        total += handles[i].state.done;
    }
    if (total != 3) return error.TotalWant3;
}
