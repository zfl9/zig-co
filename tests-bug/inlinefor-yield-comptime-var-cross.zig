const std = @import("std");
// A3: inline for 展开内 @yield 含 comptime var（P2）
// inline for (0..3) 内 comptime var v 递增后 @yield，验证展开后多段重载与 comptime var 帧槽。
z_fn worker() u32 {
    var sum: u32 = 0;
    inline for (0..3) |i| {
        comptime var v: u32 = i;
        v += 1;
        sum += v;
        @yield();
        sum += v;
    }
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    // i=0: v=1 sum=1 yield 1→2; i=1: v=2 sum=4 yield 6; i=2: v=3 sum=9 yield 12
    if (rt.result != 12) @panic("inlinefor comptime var fail");
}
