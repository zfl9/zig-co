// 【V81 转正】@intFromPtr/@ptrFromInt 指针往返跨挂起：地址取值特判——
// int_from_ptr 的 AIR bitcast（usize←指针）取的是槽【地址】非【内容】：
// 帧内派生槽（derived/slot 根）地址跨挂起恒定，用户写穿越只改内容不改
// 地址 → 写穿越判据不适用，放行。误杀机理：zMemRootId 对派生链判
// unknown → zUserStoreBetween 全扫误把 p 的初始化写当成对 x 槽的穿越
// 写。裸栈 local 根的地址跨段悬垂，仍拒绝。
const std = @import("std");
// 指针→整数→指针往返（@intFromPtr/@ptrFromInt）跨挂起 deref。
// 期望：42。

z_fn job() u32 {
    var x: u32 = 42;
    const addr = @intFromPtr(&x);
    const p: *u32 = @ptrFromInt(addr);
    @yield();
    return p.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL int-ptr-roundtrip-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok int-ptr-roundtrip-cross: {d}\n", .{got});
}

