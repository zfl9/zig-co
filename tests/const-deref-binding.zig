// 【V75】指针 deref 值绑 const（`const v = p.*`，p 为 @ptrCast 产出）。
// 机制：链下潜区分"一阶 load（读槽）"与"二阶 load（对值的 deref）"——
// deref 记 step（类型 childType 降一层），否则根槽类型 *u8 被当 v 类型
// （"expected '*u8', found 'u8'" 误拒，plain fn 同代码正常）。
// 【tests-bug】z_fn 内 `const v = <@ptrCast/@volatileCast 产出的指针>.*`
// → 编译期类型错乱拒绝（expected type '*u8', found 'u8'），非跨段专属。
// 症状: 同一代码在 plain fn 编译+运行正常（52）；z_fn 内**无 @yield** 也报
//       错（2026-08-28 实验 t5/t7 vs t8 决定性对比）——与快照/跨段无关，
//       是 z_fn const 绑定路径（validate_const 收集/类型推导）对
//       跨类型指针 deref 的误判：期望 '*u8' 却见 'u8'，疑似把 const
//       绑定目标预注册为指针槽类型（child 类型与槽 decl 类型不同时露馅）。
// 绕过: `@yield(); return p.*;`（直接 deref 不 const 绑定）正常
//       （tests/ptrcast-cross.zig 即此形态）。
// 期望终态: `const v = p.*` 在 z_fn 内正常编译（与 plain fn 同语义）。
// 下一步: 抓 konst 绑定的类型推导链（z_fn 特有 transform），比对帧槽
//        child 类型与 decl 类型差异分支。
const std = @import("std");
z_fn job() u32 {
    var x: u32 = 0x1234;
    const p: *u8 = @as(*u8, @ptrCast(&x));
    const v = p.*;
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    std.debug.print("ok: {d}\n", .{rt.result});
}
