const std = @import("std");
// z_fn anytype 参数——按具体类型去重（u32 vs f64 独立实例，@TypeOf 返回）
// 覆盖：param_anytype 实例化未填 synth_map、comptime_args 去重、PerThread 占位、zReload 类型
z_fn f(val: anytype) @TypeOf(val) {
    @yield();
    return val;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{@as(u32, 7)});
    while (@resume(r1) != 1) {}
    if (r1.result != 7) @panic("u32 fail");
    const r2 = try @spawn(a, f, .{@as(f64, 3.5)});
    while (@resume(r2) != 1) {}
    if (r2.result != 3.5) @panic("f64 fail");
}
