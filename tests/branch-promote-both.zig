const std = @import("std");
// Boundary: z_call inside an if branch (one suspending subtask per branch)
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker(flag: bool) u32 {
    if (flag) {
        const a = z_call leaf(1);
        @yield();
        return a;
    } else {
        const b = z_call leaf(2);
        @yield();
        @yield();
        return b;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt1 = try @spawn(alloc, worker, .{true});
    const rt2 = try @spawn(alloc, worker, .{false});
    const s1 = @resume(rt1);
    const s2 = @resume(rt2);
    const s3 = @resume(rt1);
    const s4 = @resume(rt2);
    const s5 = @resume(rt1);
    const s6 = @resume(rt2);
    const s7 = @resume(rt2);
    std.debug.print("t:{d}{d}{d}{d}{d}{d}{d}\n", .{ s1, s2, s3, s4, s5, s6, s7 });
        std.debug.print("VAL[rt1]={d}\n", .{rt1.result});
if (rt1.result != 10) @panic("value mismatch");
        std.debug.print("VAL[rt2]={d}\n", .{rt2.result});
if (rt2.result != 20) @panic("value mismatch");
}
