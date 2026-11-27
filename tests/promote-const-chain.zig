const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// const chain: an arithmetic result based on a slot-backed value across multiple suspends
// c = a + b is generated in segment 2 (ZIR order) and c is used in segment 3 -- c's AIR value depends on a's
// slot reload, and without re-analysis the load c references is a dead value from segment 1.
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
zfn worker() u32 {
    const a: u32 = zcall leaf(1); // call-result slot (a suspend follows)
    const b: u32 = zcall leaf(2); // call-result slot (a suspend follows)
    const c = a + b; // segment 2 generates the add with inputs from segment 2's reloaded a/b
    const d: u32 = zcall leaf(3); // third suspend: reload a/b/c
    return c + d;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Three suspensions; drive exactly to completion (signals are gone).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 60) return error.ValueMismatch;
}
