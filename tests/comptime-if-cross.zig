// [V75] `if (comptime c)` compile-time branch pruning across a suspend.
// Three fixes together: reading the block_comptime extra layout (an out-of-bounds crash -> zBlockLikeBody
// dispatch); double execution of block replay containing a store (got 84 -> the store check in
// zBlockReplaySafe);
// the un_node tag grouping in zInstSrc (error-path robustness).
// [tests-bug] `if (comptime c)` compile-time branch pruning inside a z_fn -> compiler panic
// (reached unreachable code, the same panic shape as p06/p10/p12).
// Symptom: `const c = comptime true; if (comptime c) {...}` inside a z_fn aborts at compile time
//       (SIGABRT) -- the comptime condition branch and the frame analysis/guard chain interaction
//       is unhandled.
// Expected end state: the normal 42 (only the runtime path enters the frame after pruning).
// Next step: capture the panic stack and compare it with p06/p10/p12 to see whether the crash site matches.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// `if (comptime c)` compile-time branch pruning plus a suspend.
// Expect: 42 (21*2).

z_fn job() u32 {
    const c = comptime true;
    var n: u32 = 21;
    if (comptime c) {
        n *= 2;
    } else {
        n += 1;
    }
    _ = @yield();
    return n;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL comptime-if-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-if-cross: {d}\n", .{got});
}

