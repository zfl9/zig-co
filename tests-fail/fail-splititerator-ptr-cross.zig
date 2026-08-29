// error: 局部变量类型 = 泛型实例（SplitIterator(u8,…)）——声明期帧
//        合成时类型不可解：var it 的帧槽化需声明期求值 splitScalar call
//        （泛型实例化），闭包上下文未建立（V80 泛型族实证，同
//        fail-generic-method-const-bind）→ 局部无法帧化 → 拒绝。
//        改写路径：collect 到 slice 后跨段遍历（slice 是具体类型可帧化）。
// 【tests-bug】SYM-ZERO 复发（同族）：std.mem.splitScalar 泛型迭代器
// + it.next() 方法调用跨段 → 分析失败 → symtab assert 崩（idx=1947）。
// 期望终态: 正常 16 或优雅拒绝。
const std = @import("std");
// std.mem.splitScalar 迭代器跨挂起（迭代器状态机 = slice+索引 跨段）。
// 期望：16（1*10 + 1("d") + 1*5）。

z_fn job() u32 {
    const text = "a,b,c,d,e";
    var it = std.mem.splitScalar(u8, text, ',');
    const first = it.next().?;
    _ = it.next();
    _ = it.next();
    @yield();
    const nxt = it.next().?;
    var n: u32 = 0;
    while (it.next()) |_| {
        n += 1;
    }
    return first.len * 10 + nxt.len + n * 5;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 16) {
        std.debug.print("FAIL split-iterator-cross: got {d} want 16\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok split-iterator-cross: {d}\n", .{got});
}

