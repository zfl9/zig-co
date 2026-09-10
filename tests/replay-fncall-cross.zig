const std = @import("std");
// [Replay-recompute survey A6] plain call: const v = g(x); x written to 5 afterwards (g is pure).
// Semantics expect 2 (the V73 call-collection path should land in a value slot); recompute or a
// collection miss gives 10 or a REJECT.
fn g(y: u32) u32 { return y * 2; }
z_fn job() u32 {
    var x: u32 = 1;
    const v = g(x);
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
        std.debug.print("FAIL replay-fncall: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-fncall: {d}\n", .{got});
}
