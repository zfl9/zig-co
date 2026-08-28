// 【tests-bug】SYM-ZERO 复发（V73 后第 1-3 例）：泛型方法调用跨段。
// `std.crypto.random.int(u32)`（泛型方法，comptime 类型参数）——
// z_fn 内 const 绑定跨挂起 → 收集/类型推导缺泛型 field_call 形态
// → 守卫拒 → body 分析失败 → 半成品 NAV → symtab assert 崩。
// 同族: arena-alloc（allocator().alloc 泛型）/ split-iterator
// （splitScalar 泛型迭代器 + it.next() 方法）。
// 期望终态: 泛型方法调用跨段正常（或优雅拒绝不崩）。
// 下一步: scanZCallPromotions/plainCallRetTy 补泛型 field_call 推导
//        （comptime 参数类型 → 实例化 ret ty）。
const std = @import("std");
// V74 改写（var 显式类型 lift）：std.crypto.random.int 泛型方法
// 跨挂起（随机值——范围断言）。期望：0..999。

z_fn job() u32 {
    var r: u32 = std.crypto.random.int(u32);
    _ = &r;
    @yield();
    return r % 1000;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got >= 1000) {
        std.debug.print("FAIL crypto-random-cross: got {d} want <1000\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok crypto-random-cross: {d}\n", .{got});
}

