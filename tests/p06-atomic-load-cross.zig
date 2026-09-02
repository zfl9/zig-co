// 【tests-bug】@atomicLoad 跨挂起 → 编译器 panic（reached unreachable code）。
// 症状: z_fn 内 `const v = @atomicLoad(u32, &g, .monotonic); @yield(); return v+1;`
//       编译期 SIGABRT "Panicked while dumping inner panic stack: reached
//       unreachable code"（探针矩阵 CRASH）。原子读的 Air tag（atomic_load）
//       或跨段守卫/重放链上有未处理分支。下一步：插桩抓 panic 栈，查
//       zReloadZCallResults / 快照守卫的 tag switch 是否覆盖 atomic_load。
// V74 改写（var 显式类型 spill）：期望 42/6。
const std = @import("std");
// 探针：@atomicLoad 全局 u32 跨挂起。
// 期望：正常 6。
var g: u32 = 5;
z_fn job() u32 {
    var v: u32 = @atomicLoad(u32, &g, .monotonic);
    @yield();
    v += 1;
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL p06-atomic-load-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p06-atomic-load-cross: {d}\n", .{got});
}
