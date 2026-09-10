const std = @import("std");
// A bool parameter plus a two-suspend state machine: writes between segments and branch use of the parameter.
// Expect: 42 ((1+1)*21).
z_fn job(mode: bool) u32 {
    var n: u32 = 1;
    @yield();
    n += 1;
    @yield();
    if (mode) n *= 21;
    return n;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{true});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL state-machine-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok state-machine-cross: {d}\n", .{got});
}
