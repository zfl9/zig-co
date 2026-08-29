// 【V82-3d 转正】泛型实例方法调用（Wrap(u32).get()）结果绑 const
// 跨挂起：fieldCallRetTy obj 推导抽取 zFieldCallObjTy（递归支持
// ref 包裹）——make_ptr_const 的 block_comptime 类型 ref 不再被
// V80 陈旧守卫拦截，走 zirTypeInstLazy B3 执行门（V82-3b 后 scan
// 期闭包上下文完整，p10a 实证）；zirStructMethodRetTy ret_ty body
// 求值切实例 namespace（closure_get 从实例 captures 取 T）。
const std = @import("std");
// 泛型实例方法调用结果跨挂起。
// 期望：6。
fn Wrap(comptime T: type) type {
    return struct {
        v: T,
        fn get(self: @This()) T { return self.v; }
    };
}
z_fn job() u32 {
    const w: Wrap(u32) = .{ .v = 5 };
    const x = w.get();
    @yield();
    return x + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL generic-method-const-bind-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok generic-method-const-bind-cross: {d}\n", .{got});
}
