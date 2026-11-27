// [tests-bug] Replay-recompute survey A5 (a new crash point): `const v=x; const w=v*2; x=5;`
// -> **compiler panic** (reached unreachable code) -- a chained const reference
// (w's operand is v, which is not a frame slot but was bound earlier) crashes on the cross-segment
// recompute/collection path.
// Not a wrong value -- it blows up earlier than a wrong value.
// Expected end state: the normal 2.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// [Replay-recompute survey A5] load binding followed by chained arithmetic: const v = x; const w = v*2;
// x written to 5 afterwards. Semantics expect 2 (v lands in a snapshot slot = 1 -> w = 2); if w is
// recomputed and v's slot is
// polluted it gives 10.
zfn job() u32 {
    var x: u32 = 1;
    const v = x;
    const w = v * 2;
    x = 5;
    @yield();
    return w;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 2) {
        std.debug.print("FAIL replay-load-chain: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-load-chain: {d}\n", .{got});
}
