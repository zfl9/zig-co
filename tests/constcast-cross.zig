const std = @import("std");
// Probe: @constCast removes const, then the pointer deref crosses a suspend.
// Expect: the normal 6.
z_fn job() u32 {
    var x: u32 = 5;
    const p: *const u32 = &x;
    const q = @constCast(p);
    @yield();
    return q.* + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL p11-constcast-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p11-constcast-cross: {d}\n", .{got});
}
