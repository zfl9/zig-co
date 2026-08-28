const std = @import("std");
// V73 收官（原 tests-bug/struct-method-call-link-crash.zig）：struct 方法
// 调用快照读跨挂起。
//
// 取证链（QDIAG 插桩实证）：方法调用 c.get() 的 AstGen tag 是 field_call
// （非 .call）——scanZCallPromotions 收集、plainCallRetTy 推导、重放短路
// （zReplayPromotedCall）全按 .call 编写 → 方法调用从不进 pcalls → 提升
// 缺席 → 守卫拒 → z_fn body 分析失败 → 半成品 NAV 进链接 → 空名符号
// symtab assert 崩。修复 F/G 三件套：
//   - scanZCallPromotions 收集 .field_call（auto/never_tail/always_inline）
//   - fieldCallRetTy：obj 值指令→struct→field func / decl 反查 ret ty
//   - zirStructMethodRetTy：扫描期方法 nav 未创建，从 struct 声明期 ZIR
//     （struct_decl extra 的 decls body）反查 declaration→func ret_ty
//
// 语义：v = c.get() 快照 5（提升槽，边界 reload 保鲜）；c.inc() 后 c.n=6；
// 挂起后 return v*1000 + c.n → 5006。
const Counter = struct {
    n: u32,
    fn inc(self: *Counter) void {
        self.n += 1;
    }
    fn get(self: Counter) u32 {
        return self.n;
    }
};

z_fn job() u32 {
    var c = Counter{ .n = 5 };
    const v = c.get();
    c.inc();
    @yield();
    return v * 1000 + c.n;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 5006) {
        std.debug.print("FAIL method-call-snapshot: got {d} want 5006\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok method-call-snapshot: {d}\n", .{got});
}
