const std = @import("std");
// slice / optional written across a suspend and read back
z_fn fill(s: []u8, v: u8) u8 {
    @yield();
    for (s) |*b| b.* = v;
    @yield();
    var sum: u8 = 0;
    for (s) |b| sum +%= b;
    return sum;
}

z_fn optLen(s: ?[]const u8) usize {
    @yield();
    if (s) |v| return v.len;
    return 0;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    var buf: [4]u8 = .{ 0, 0, 0, 0 };
    const r1 = try @spawn(a, fill, .{ buf[0..], @as(u8, 3) });
    while (@resume(r1) != 1) {}
    if (r1.result != 12) @panic("fill want 12");
    for (buf) |b| if (b != 3) @panic("buf bad");
    const r2 = try @spawn(a, optLen, .{@as(?[]const u8, "hi")});
    while (@resume(r2) != 1) {}
    if (r2.result != 2) @panic("opt want 2");
    const r3 = try @spawn(a, optLen, .{@as(?[]const u8, null)});
    while (@resume(r3) != 1) {}
    if (r3.result != 0) @panic("null want 0");
}
