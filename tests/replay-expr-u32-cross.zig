// [tests-bug] Replay-recompute survey A1 (confirmed): `var x:u32=1; const v=x*2; x=5;
// @yield(); return v;` -> got **10** want 2. A bin_op const binding is recomputed across segments from the
// slot reference (5*2), polluted by the source write. The family (errset-merge 58, neg-arith 94,
// upcast overflow, the replay shapes) -- the primary root-cause target.
const std = @import("std");
// [Replay-recompute survey A1] u32 arithmetic bin_op: const v = x*2; x written to 5 afterwards.
// Semantics expect 2 (a snapshot); the recompute path (slot reference) gives 10.
z_fn job() u32 {
    var x: u32 = 1;
    const v = x * 2;
    x = 5;
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 2) {
        std.debug.print("FAIL replay-expr-u32: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-expr-u32: {d}\n", .{got});
}
