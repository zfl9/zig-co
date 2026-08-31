// R1-1f: @resume 返回值精确语义（正确理解版）——
// @spawn 发起即运行到第一个挂起点；@resume 是接续：
//   返回 0 = 任务在挂起点让出（还没完成）
//   返回 1 = 任务完成，result 就绪
// 双 yield 线性任务：spawn 消耗 yield#1 → resume#0 挂起在 yield#2(0)
// → resume#1 完成(1)。
const std = @import("std");

z_fn linear(v: u32) u32 {
    var acc: u32 = v;
    @yield();
    acc += 1;
    @yield();
    acc += 10;
    return acc;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, linear, .{7});
    // @spawn 已运行到第一个 @yield 挂起。第一次 @resume 接续：
    // 执行 acc+=1 → 到第二个 @yield 挂起 → 返回 0。
    const r0 = @resume(rt);
    if (r0 != 0) std.debug.panic("r0 want 0 (suspend at 2nd yield), got {d}", .{r0});
    // 第二次 @resume 接续：acc+=10 → return 18 → 返回 1，result 就绪。
    const r1 = @resume(rt);
    if (r1 != 1) std.debug.panic("r1 want 1 (done), got {d}", .{r1});
    if (rt.result != 18) std.debug.panic("result want 18, got {d}", .{rt.result});
}
