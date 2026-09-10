const std = @import("std");
const Point = struct { x: i32, y: i32 };
// Multiple parameters and types: u32 + struct + bool used across a suspend (the frame params slot layout;
// a non-scalar type parameter entering the frame is copied and aligned)
z_fn worker(n: u32, p: Point, b: bool) u32 {
    @yield();
    const r: u32 = @intCast(p.x + p.y);
    return r + n + @intFromBool(b); // 30 + 2 + 1 = 33
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{2, Point{ .x = 10, .y = 20 }, true});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    if (rt.result != 33) @panic("value mismatch");
}
