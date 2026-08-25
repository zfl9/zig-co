const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v; }
const St = union(enum) {
    num: u32,
    pair: struct { a: u32, b: u32 },
};
z_fn worker() u32 {
    var s = St{ .num = 7 };
    _ = z_call leaf(1);
    s = St{ .pair = .{ .a = 2, .b = 3 } };
    switch (s) {
        .pair => |pp| return pp.a * 10 + pp.b,
        else => return 0,
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 23) @panic("want 23");
}
