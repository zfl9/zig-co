const std = @import("std");
// M2.5 普通 const-call 结果提升：非 z_call 的普通函数调用，const 绑定后
// 跨挂起使用。AstGen 对局部 const 不生成 alloc（裸 call + validate_const），
// 无法走 locals/inferred-spill 槽机制 → 曾是坑 48 编译拒绝（更早为 x86
// genSetReg panic）。V64 起 scanZCallPromotions 识别该形态（其后有挂起
// 事件的候选），结果存帧槽 + 边界 reload，重放路径从槽读。
fn helper(x: u32) u32 {
    return x * 3;
}
z_fn worker() u32 {
    const a = helper(4); // 12：挂起前求值 → 提升到帧槽 pj=0
    @yield();
    const b = helper(a + 1); // 39：挂起后求值、无后续事件 → 不提升
    return a + b; // 51：跨段读取 a 必须走槽重载
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 51) @panic("want 51");
}
