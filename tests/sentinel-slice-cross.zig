const std = @import("std");
// 哨兵切片字段（[:0]const u8）跨挂起：len + 元素读。
// 期望：144（5*8+104）。
const S = struct { name: [:0]const u8 };
z_fn job() u32 {
    const s: S = .{ .name = "hello" };
    const n: u32 = @intCast(s.name.len);
    @yield();
    return n * 8 + s.name[0];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 144) {
        std.debug.print("FAIL sentinel-slice-cross: got {d} want 144\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok sentinel-slice-cross: {d}\n", .{got});
}
