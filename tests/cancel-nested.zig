const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Nested cancel propagation: inside leaf2 @task() returns the *root* frame (the A frame, not leaf2/leaf);
// the zcall result chain in leaf/a checks root.canceled -- on cancel it finishes early (skipping
// the code after the zcall)
zfn leaf2() u32 {
    _ = @yield();
    const me = @task(); // = the A frame
    std.debug.print("leaf2 task={*} ", .{me});
    return 5;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn leaf() u32 {
    _ = zcall yield_leaf();
    const r = zcall leaf2(); // on cancel: after leaf2 finishes, leaf checks A.canceled -> finishes early
    std.debug.print("leaf-after ", .{}); // no printing on cancel
    return r + 1;
}
zfn a() u32 {
    const r = zcall leaf(); // on cancel: after leaf finishes, a checks A.canceled -> finishes early
    std.debug.print("a-after ", .{}); // no printing on cancel
    return r + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, a, .{});
    defer task.free(alloc);
    // @spawn consumes a's first suspend (leaf's @yield is consumed inside a's first drive by the zcall loop)
    // s1: leaf executes again -> constructs zcall leaf2 -> leaf2's first drive suspends at @yield
    // s2: leaf2 finishes its re-drive -> leaf's cancel check (canceled) -> a's cancel check
    // (canceled) -> finishes
    // s3: already done
    @cancel(task, .{});
    // Drive to completion (drive counts differ from the signal era: cancel itself
    // drives; re-driving done is UB).
    while (task.state == .yielded) @resume(task, .{});
    switch (task.state) {
        .done, .canceled => {},
        else => return error.NotConverged,
    }
}
