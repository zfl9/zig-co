// 【tests-bug】@errorReturnTrace() 跨挂起 → 编译器 panic（reached unreachable code）。
// 症状: `const t = @errorReturnTrace(); @yield(); return if (t==null) 5 else 6;`
//       编译期 SIGABRT（与 p06/p10 同为 reached unreachable code——疑同类
//       未处理 Air/tag 分支）。下一步：抓栈，若三者在同一崩溃点则一并修。
// 期望终态: 正常 5（无错误上下文返回 null）。
const std = @import("std");
// 探针：@errorReturnTrace() 跨挂起（无错误上下文 → null）。
// 期望：5（trace 状态跨段一致快照）。
z_fn job() u32 {
    var t: ?*std.builtin.StackTrace = @errorReturnTrace();
    _ = &t; // 取址抑制 never-mutated lint
    const first = t == null;
    @yield();
    var t2: ?*std.builtin.StackTrace = @errorReturnTrace();
    _ = &t2;
    const second = t2 == null;
    // 跨段一致性：trace 状态挂起前后相同（各自快照）→ 5；漂移 → 6。
    return if (first == second) 5 else 6;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 5) {
        std.debug.print("FAIL p12-errtrace-cross: got {d} want 5\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p12-errtrace-cross: {d}\n", .{got});
}
