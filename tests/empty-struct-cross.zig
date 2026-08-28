const std = @import("std");
// 空 struct 值跨挂起返回（零大小类型）。
// 期望：相等断言通过。
const Emp = struct {};
z_fn job() Emp {
    const e: Emp = .{};
    @yield();
    return e;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (@sizeOf(@TypeOf(rt.result)) != 0) return error.SnapshotViolation;
    std.debug.print("ok empty-struct-cross\n", .{});
}
