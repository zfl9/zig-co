// R2-2: @call(.z_call, ...) 应优雅拒绝——z_call 是关键字，不是 modifier。
const std = @import("std");

z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

z_fn mid() u32 {
    // @call 的 z_call modifier 不被支持：编译器应优雅拒绝
    return @call(.z_call, leaf, .{3});
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, mid, .{});
    _ = @resume(rt);
}
