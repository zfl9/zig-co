// [tests-bug] Replay-recompute survey A3 (confirmed): `const b=x<10; x=50;` -> got 5
// want 2 (a comparison bin_op is recomputed too). A bool value binding suffers the same.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [Replay-recompute survey A3] comparison bin_op: const b = x < 10; x written to 50 afterwards.
// Semantics expect 2 (b=true snapshot); the recompute path gives 5.
z_fn job() u32 {
    var x: u32 = 1;
    const b = x < 10;
    x = 50;
    _ = @yield();
    return if (b) 2 else 5;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 2) {
        std.debug.print("FAIL replay-cmp: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-cmp: {d}\n", .{got});
}
