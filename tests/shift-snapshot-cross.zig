// `const v=x<<2; x=5;` -> got 20
// want 4 (shift recomputation). Summary: arithmetic, elem+arithmetic, comparison and shift all take
// the recompute path;
// only a pure load and an ordinary call (except the chain-shape crash; the ordinary-call shape is fine) land in a value slot.
// The boundary survey
// is complete: elimination converges on "a bin_op result binding does not land in a value slot".
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// shift bin_op: const v = x << 2; x written to 5 afterwards.
// Semantics expect 4; the recompute path gives 20.
zfn job() u32 {
    var x: u32 = 1;
    const v = x << 2;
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
    if (got != 4) {
        std.debug.print("FAIL shift-snapshot-cross: got {d} want 4\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok shift-snapshot-cross: {d}\n", .{got});
}
