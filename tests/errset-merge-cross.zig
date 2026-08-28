// 【V75】错误联合 local 的 catch 解包绑定跨挂起（catch 后源又被写）。
// 机制：block 形态 const 快照提升——catch 执行时刻值入槽，e=7 的
// 用户写不污染快照（errset-merge 错值 58 vs 42 根治）。
const std = @import("std");
// 不同错误集合并（E1 值跨段后 coerce 到 E2 返回）+ catch。
// 期望：42。
const E1 = error{A};
const E2 = error{B};
z_fn job() u32 {
    var e: E1!u32 = 5;
    const v = e catch 0;
    e = 7;
    @yield();
    return v * 8 + 2;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL errset-merge-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok errset-merge-cross: {d}\n", .{got});
}

