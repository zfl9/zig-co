const std = @import("std");
// struct 字段指针别名写跨挂起：p=&s.x; p.*=9; @yield(); return s.x。
// 指针新鲜读语义：挂起后 s.x 读的是帧槽当前值 9（非快照，写入方是用户
// 自己的指针），期望 9。
const Pair = struct { x: u32, y: u32 };

z_fn job() u32 {
    var s = Pair{ .x = 5, .y = 3 };
    const p = &s.x;
    p.* = 9;
    @yield();
    const result = s.x;
    if (result != 9) @panic("ptr field store cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 9) @panic("wrong result");
}
