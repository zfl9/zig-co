// `var x:u32=1; const v=x*2; x=5;
// @yield(); return v;` -> got **10** want 2. A bin_op const binding is recomputed across segments from the
// slot reference (5*2), polluted by the source write. The family (error-set-merge 58, negative-arithmetic 94,
// upcast overflow, the replay shapes) -- the primary root-cause target.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// u32 arithmetic bin_op: const v = x*2; x written to 5 afterwards.
// Semantics expect 2 (a snapshot); the recompute path (slot reference) gives 10.
zfn job() u32 {
    var x: u32 = 1;
    const v = x * 2;
    x = 5;
    @yield();
    return v;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 2) {
        std.debug.print("FAIL u32-arithmetic-snapshot-cross: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok u32-arithmetic-snapshot-cross: {d}\n", .{got});
}
