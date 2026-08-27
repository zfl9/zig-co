const std = @import("std");
// 推断类型 var 绑定 z_call 结果后跨挂起使用：V69 重放层已正确处理
// （早前 expect-fail 担心的重放读垃圾不再发生——边界 reload/提升接管）；
// 本用例验证跨两段后累加结果正确。
z_fn leaf() u32 {
    @yield();
    return 5;
}
z_fn worker() u32 {
    var a = z_call leaf();
    a += 1;
    @yield();
    return a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt);
    if (@resume(rt) != 1) @panic("ldone broken");
    if (rt.result != 6) @panic("want inferred z_call var a=5+1=6 across suspend");
    std.debug.print("ok {d}\n", .{rt.result});
}