const std = @import("std");
// defer + z_call 结果交互：defer 写全局、挂起后主路径与 defer 各取一份
// z_call 结果，期望 r=42 且 g_result=42。
var g_result: u32 = 0;

z_fn helper() u32 {
    @yield();
    return 42;
}

z_fn job() u32 {
    const r = z_call helper();
    defer g_result = r;
    @yield();
    if (r != 42) @panic("defer zcall result violated");
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 42 or g_result != 42) @panic("wrong result");
}
