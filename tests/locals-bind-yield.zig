const std = @import("std");
z_fn leaf_a(v: u32) u32 {
    @yield();
    return v + 1;
}
z_fn leaf_b(v: u32) u32 {
    @yield();
    return v * 2;
}
z_fn parent() u32 {
    var acc: u32 = 100;
    const r1 = z_call leaf_a(10); // z_call 结果先绑定,acc 读取移到调用后
    acc += r1;
    @yield();
    const r2 = z_call leaf_b(20);
    acc += r2;
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    var i: u32 = 0;
    while (true) {
        i += 1;
        const sig = @resume(rt);
        std.debug.print("r{d}={d} ", .{ i, sig });
        if (sig == 1) break;
    }
    if (rt.result != 151) @panic("value mismatch");
}
