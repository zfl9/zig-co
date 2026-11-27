const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Three-level nesting: root -> mid -> leaf, with two suspend points in leaf
zfn leaf(v: u32) u32 {
    _ = @yield();
    _ = @yield();
    return v * 2;
}
zfn mid() u32 {
    const a = zcall leaf(21);
    return a + 1;
}
zfn root() u32 {
    const b = zcall mid();
    return b + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, root, .{});
    defer task.free(alloc);
    // 2 yields in the leaf, 2 drives (the spawn runs to the first yield).
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
    }
    std.debug.print("resumes={d}\n", .{n});
    if (task.state.done != 44) return error.ValueMismatch;
}
