// error: 泛型 z_fn（comptime 依赖参数）——frame 声明期合成、泛型类型
//        声明期不可布局；应优雅拒绝（编译期友好消息），不得编译器崩溃。
//
// 泛型 z_fn（comptime 依赖参数）——frame 声明期合成、泛型类型声明期不可布局
// 应优雅拒绝（编译期友好消息），不得编译器崩溃
const std = @import("std");

z_fn gen(comptime T: type, s: []const T) usize {
    @yield();
    return s.len;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const arr = [_]u8{ 1, 2, 3 };
    const rt = try @spawn(alloc, gen, .{u8, &arr});
    _ = rt;
}