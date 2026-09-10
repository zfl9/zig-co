const std = @import("std");
// [Crash variant] the `if (comptime true) 42 else 0` expression form (the statement form
// already crashes -- the expression path control).
// Expect: 42.
z_fn job() u32 {
    const v = if (comptime true) 42 else 0;
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL comptime-if-expr: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-if-expr: {d}\n", .{got});
}
