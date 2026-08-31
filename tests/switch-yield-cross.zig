const std = @import("std");
// switch 表达式各分支分别 @yield——验证控制流分叉跨段后值正确
z_fn pick(n: u32) u32 {
    const v: u32 = switch (n) {
        0 => blk: {
            @yield();
            break :blk 10;
        },
        1 => blk: {
            @yield();
            break :blk 20;
        },
        else => blk: {
            @yield();
            break :blk 30;
        },
    };
    return v + n;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    for ([_]u32{ 0, 1, 2 }) |n| {
        const r = try @spawn(a, pick, .{n});
        while (@resume(r) != 1) {}
        const expect: u32 = if (n == 0) 10 else if (n == 1) 21 else 32;
        if (r.result != expect) @panic("switch mismatch");
    }
}
