const std = @import("std");
// Minimal: z_call inside an if branch, no @yield in the branch, return after the branch
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        r = z_call leaf(1);
    } else {
        r = z_call leaf(2);
    }
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{true});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    if (rt.result != 10) @panic("value mismatch");
}
