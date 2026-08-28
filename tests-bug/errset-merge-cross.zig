// 【tests-bug】错误联合 local 的 catch 解包绑定跨挂起 → **静默错值**。
// 症状: `var e: E1!u32 = 5; const v = e catch 0; e = 7; @yield();
//        return v*8+2;` 期望 42 实测 **58**（7*8+2）——v 的绑定疑似
//       是 e 槽 payload 的引用而非值复制，后续 e=7 污染快照。
//       对照: zfn-const-catch / inferred-catch-cross-suspend 通过——
//       差异在「catch 后源 local 又被写」。静默错值 = 最严重形态，
//       优先修。
// 期望终态: 42。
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

