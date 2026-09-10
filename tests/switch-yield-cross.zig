const std = @import("std");
// Each branch of a switch expression suspends separately -- verifies that values are correct after
// control-flow forking across segments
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
