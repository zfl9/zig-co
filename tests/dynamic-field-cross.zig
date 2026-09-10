const std = @import("std");
// Probe: @field(s, "x") dynamic field snapshot read across a suspend.
// Expect: the normal 6.
const S = struct { x: u32, y: u32 };
z_fn job() u32 {
    const s: S = .{ .x = 5, .y = 3 };
    const v = @field(s, "x");
    @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL p07-dynamic-field-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p07-dynamic-field-cross: {d}\n", .{got});
}
