const std = @import("std");
// const 字符串元素读跨挂起：'h'=104 常量段数据，两处读取一致 104104。
z_fn job() u32 {
    const s = "hello";
    const v = s[0];
    @yield();
    const result = @as(u32, v) * 1000 + @as(u32, s[0]);
    if (result != 104104) @panic("const string index cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 104104) @panic("wrong result");
}
