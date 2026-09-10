const std = @import("std");
// defer interleaved with multiple z_calls (a user scenario):
//   defer registration is expanded at compile time on the return path (in reverse); a suspend
//   (jumping to lexit) bypasses
//   the defer -- after resume it continues, and the final return runs d3 d2 d1 in reverse order.
//   a uses var (an explicit type -> frame-slot promotion) across later suspend points; a const
//   across a suspend is not
//   supported yet (variable spill-on-demand is a pending item -- the compiler aborts).
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker() u32 {
    defer std.debug.print("d1 ", .{});
    var a: u32 = z_call leaf(1);   // suspend point 1 (leaf's first suspend is consumed by @spawn)
    _ = &a;
    defer std.debug.print("d2 ", .{});
    // suspend point 2; b does not cross a suspend (used directly in the return)
    const b = z_call leaf(2);
    defer std.debug.print("d3 ", .{});
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);        // leaf(1) finishes -> worker suspends in leaf(2)
    const s2 = @resume(rt);        // leaf(2) finishes -> return -> d3 d2 d1
    const s3 = @resume(rt);
    std.debug.print("t:{d}{d}{d}\n", .{ s1, s2, s3 });
    if (rt.result != 30) @panic("want a=10 + b=20 = 30, defers in reverse");
    if (s3 != 1) @panic("should complete by second resume + ldone");
}
