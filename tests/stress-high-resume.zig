const std = @import("std");
// 压力: 高频挂起——循环内 300 次 @yield, 每次 resume 走一遍 label 链。
// 期望 result = sum(0..299) = 44850。
z_fn counter(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        @yield();
        acc += i;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, counter, .{300});
    var s: u8 = 0;
    var n: usize = 0;
    while (s != 1) {
        s = @resume(r);
        n += 1;
        if (n > 1000) @panic("too many resumes");
    }
    if (r.result != 44850) @panic("value mismatch");
    std.debug.print("t:ok\n", .{});
}
