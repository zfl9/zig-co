const std = @import("std");
// *const [4]u32 array pointer indexed read across a suspend (the pointer targets arr inside the frame).
// Expect: 24 (2*10+4).

z_fn job() u32 {
    var arr: [4]u32 = .{ 1, 2, 3, 4 };
    const p: *const [4]u32 = &arr;
    @yield();
    return p[1] * 10 + p[3];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 24) {
        std.debug.print("FAIL array-ptr-index-cross: got {d} want 24\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok array-ptr-index-cross: {d}\n", .{got});
}

