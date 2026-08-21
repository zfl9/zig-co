const std = @import("std");
// 块内混合挂起: if + loop + switch 组合(计算 goto 天然支持, 无限制)
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn worker(x: u32) u32 {
    var acc: u32 = 0;
    if (x > 0) {
        acc += z_call leaf(1);   // 挂起 1(if 内 z_call)
        var i: u32 = 0;
        while (i < 2) : (i += 1) {
            @yield();            // 挂起 2, 3(loop 内 @yield)
            acc += i;
        }
        switch (acc) {
            0 => acc += 1,
            else => acc += 10,
        }
    } else {
        acc = 42;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{7});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    std.debug.print("n={d}\n", .{n});
    if (rt.result != 12) @panic("value mismatch");
}
