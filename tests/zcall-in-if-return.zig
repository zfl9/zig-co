const std = @import("std");
// Minimal: a const z_call inside an if branch with a direct return in the branch
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker(flag: bool) u32 {
    if (flag) {
        const a = z_call leaf(1);
        return a;
    }
    return 0;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{true});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    if (rt.result != 10) @panic("want if-branch z_call result 10");
    if (s1 != 1 or s2 != 1) @panic("should finish on first resume + ldone");
}
