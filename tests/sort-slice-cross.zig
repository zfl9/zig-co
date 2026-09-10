const std = @import("std");
// std.sort.block sorts an in-frame slice, rewrites it and reads across a suspend.
// Expect: 16 (1*10+6).
fn lt(_: void, a: u32, b: u32) bool { return a < b; }
z_fn job() u32 {
    var arr = [_]u32{ 4, 1, 3, 2 };
    std.sort.block(u32, &arr, {}, lt);
    const v = arr[0];
    arr = .{ 9, 8, 7, 6 };
    @yield();
    return v * 10 + arr[3];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 16) {
        std.debug.print("FAIL sort-slice-cross: got {d} want 16\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok sort-slice-cross: {d}\n", .{got});
}

