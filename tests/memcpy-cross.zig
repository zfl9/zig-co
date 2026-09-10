const std = @import("std");
// Probe: @memcpy fills a local array; an element snapshot read crosses a suspend.
// Expect: the normal 41.
z_fn job() u32 {
    var dst: [4]u32 = [_]u32{0} ** 4;
    const src = [_]u32{ 1, 2, 3, 4 };
    @memcpy(&dst, &src);
    const v = dst[3];
    @yield();
    return v * 10 + dst[0];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 41) {
        std.debug.print("FAIL p08-memcpy-cross: got {d} want 41\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p08-memcpy-cross: {d}\n", .{got});
}
