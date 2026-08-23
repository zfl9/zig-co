// z_fn 推断错误集返回值 (!T)——frame 的 result 槽在声明期合成、推断错误集
// 此时无具体布局（需等函数体分析）
// 应优雅拒绝（声明期友好消息，指向 z_fn），不得崩溃/误导
const std = @import("std");

z_fn half(id: u32) !u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, half, .{4});
    _ = rt;
}