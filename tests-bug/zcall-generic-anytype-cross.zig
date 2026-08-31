const std = @import("std");
// P4: z_call 泛型与 @spawn 同权（B2 真形态）
// 任何 z_fn 均可被 @spawn，亦应可被 z_call；当前 z_call 泛型（anytype/comptime）
// 被 Sema 判为 normal function（Sema.zig:1963/3048 z_fn_frame_ty 未含模板）。
// 本探针以最小复现暴露该不一致：generic leaf 被 z_call。
z_fn genericAdd(a: anytype, b: anytype) @TypeOf(a + b) {
    return a + b;
}
z_fn worker() u32 {
    const v = z_call genericAdd(@as(u32, 3), @as(u32, 4));
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    if (rt.result != 7) @panic("zcall generic anytype fail");
}
