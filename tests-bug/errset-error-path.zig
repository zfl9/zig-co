// 【tests-bug】z_fn 帧结果槽类型跟随返回表达式而非声明返回类型。
// 症状: job 声明 `E2!u32`：错误路径 `return error.B` → rt.result 是
//       error{B}!u32（main 可 if 解包）；成功路径 `return 裸值` →
//       rt.result 呈现 **u32**（错误联合被剥）——测试里跨段成功返回
//       的错值实锤（errset-merge-cross 58 vs 42）。帧合成/结果槽类型
//       推导未统一走声明返回类型。
// 期望终态: rt.result 恒为 error{B}!u32（与 anyerror 对照一致）。
const std = @import("std");
// 【呈现探测】显式错误集返回 error 路径：rt.result 的呈现。
// 对照 zfn-error-union（anyerror）if 解包正常；显式错误集（E2）是否
// 剥成 payload？错误值如何编码？——探针只打印不断言（分拣取证用）。
const E2 = error{B};
z_fn job() E2!u32 {
    @yield();
    return error.B;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const raw = rt.result;
    if (raw) |v| {
        std.debug.print("errset-error-path: BUG payload={d} type={s}（应走错误路径）\n", .{ v, @typeName(E2!u32) });
        return error.SnapshotViolation;
    } else |e| {
        std.debug.print("ok errset-error-path: err={s} type={s}\n", .{ @errorName(e), @typeName(E2!u32) });
    }
}
