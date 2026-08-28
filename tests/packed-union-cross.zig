const std = @import("std");
// 探针：packed union 字段读跨挂起（u32/f32 共享 32bit 布局，字段访问 = bitcast 链）。
// 期望：正常 7。
const PU = packed union { a: u32, b: f32 };
z_fn job() u32 {
    const u: PU = .{ .a = 7 };
    @yield();
    return u.a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 7) {
        std.debug.print("FAIL p02-packed-union-cross: got {d} want 7\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p02-packed-union-cross: {d}\n", .{got});
}
