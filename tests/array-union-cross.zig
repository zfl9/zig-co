const std = @import("std");
// [3]union(enum) element value copy across a suspend plus a source element tag switch.
// Expect: 50 (a=5 snapshot *10).
const U = union(enum) { a: u32, b: f32 };
z_fn job() u32 {
    var arr: [3]U = .{ .{ .a = 5 }, .{ .b = 2.5 }, .{ .a = 9 } };
    const tag0 = arr[0];
    arr[0] = .{ .b = 1.5 };
    @yield();
    return switch (tag0) {
        .a => |x| x * 10,
        .b => 0,
    };
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 50) {
        std.debug.print("FAIL array-union-cross: got {d} want 50\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok array-union-cross: {d}\n", .{got});
}

