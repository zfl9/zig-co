// [tests-bug] Replay-recompute survey A4 (confirmed): `const v=x<<2; x=5;` -> got 20
// want 4 (shift recomputation). Summary: arithmetic, elem+arithmetic, comparison and shift all take
// the recompute path;
// only a pure load and a plain call (except the A5 chain crash; A6 is fine) land in a value slot.
// The boundary survey
// is complete: elimination converges on "a bin_op result binding does not land in a value slot".
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [Replay-recompute survey A4] shift bin_op: const v = x << 2; x written to 5 afterwards.
// Semantics expect 4; the recompute path gives 20.
z_fn job() u32 {
    var x: u32 = 1;
    const v = x << 2;
    x = 5;
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 4) {
        std.debug.print("FAIL replay-shift: got {d} want 4\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-shift: {d}\n", .{got});
}
