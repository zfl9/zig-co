const std = @import("std");
// @errorName first slice byte plus @intFromError across a suspend.
// Expect: 65 ('A').
const E = error{Alpha};
z_fn job() u32 {
    const e: E = error.Alpha;
    const nm = @errorName(e);
    const i = @intFromError(e);
    @yield();
    return nm[0] + (i & 0);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 65) {
        std.debug.print("FAIL errname-int-cross: got {d} want 65\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok errname-int-cross: {d}\n", .{got});
}

