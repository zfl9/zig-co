const std = @import("std");
z_fn fill(buf: []u32, v: u32) u32 { @yield(); for (buf) |*b| b.* = v; return @intCast(buf.len); }
z_fn worker() u32 {
    var data: [6]u32 = undefined;
    const half = data[0..3];
    const rest = data[3..];
    _ = z_call fill(half, 1);
    _ = z_call fill(rest, 2);
    @yield();
    var sum: u32 = 0;
    for (data) |x| sum += x * x;
    return sum + @as(u32, @intCast(data.len));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 21) @panic("want 21");
}
