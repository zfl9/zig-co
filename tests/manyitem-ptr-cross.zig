const std = @import("std");
// [*]u32 unbounded pointer indexed across a suspend (pointing at an array inside the frame).
// Expect: 60 (20+40).

z_fn job() u32 {
    var arr: [4]u32 = .{ 10, 20, 30, 40 };
    const p: [*]u32 = &arr;
    @yield();
    return p[1] + p[3];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 60) {
        std.debug.print("FAIL manyitem-ptr-cross: got {d} want 60\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok manyitem-ptr-cross: {d}\n", .{got});
}

