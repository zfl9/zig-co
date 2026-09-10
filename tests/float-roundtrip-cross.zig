const std = @import("std");
// f32 -> int -> f32 round trip across a suspend.
// Expect: 42.

z_fn job() u32 {
    const f: f32 = 42.0;
    const i: u32 = @intFromFloat(f);
    const g: f32 = @floatFromInt(i);
    @yield();
    return @intFromFloat(g);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL float-roundtrip-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok float-roundtrip-cross: {d}\n", .{got});
}
