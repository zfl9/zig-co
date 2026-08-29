// 【V80 转正】非泛型方法调用（field_call）结果绑 const 跨挂起：
// fieldCallRetTy 补 obj 形态 make_ptr_const（const local）+ param——
// 类型推导接 zSnapDestTy；M2.5 普通 const-call 提升槽机制接管。
// 泛型实例 obj（Wrap(u32).get()）scan 期闭包上下文缺失（closure_get
// 空 captures panic 实证），仍优雅拒绝，见 tests-fail 同名文件。
const std = @import("std");
// 非泛型 struct 方法调用结果跨挂起。
// 期望：6。
const S = struct { v: u32, fn get(self: S) u32 { return self.v; } };
z_fn job() u32 {
    const s: S = .{ .v = 5 };
    const x = s.get();
    @yield();
    return x + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL plain-method-const-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok plain-method-const-cross: {d}\n", .{got});
}
