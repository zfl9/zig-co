const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Large-frame stress: 10 types promoted together and all live between two suspends
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u32 {
    var a1: u32 = 1;
    var a2: u64 = 2;
    var a3: i32 = -3;
    var a4: bool = true;
    var a5: f64 = 5.5;
    var a6: [4]u32 = .{ 6, 6, 6, 6 };
    var a7: ?u32 = 7;
    var a8: u32 = 8;
    var a9: u16 = 9;
    var a10: u8 = 10;
    _ = z_call leaf(a1);
    a1 += a9;
    a2 += a10;
    if (a4) a3 -= 1;
    a5 += 0.5;
    a6[2] += 1;
    if (a7) |*p| p.* += 1;
    a8 += 1;
    _ = z_call yield_leaf();
    a1 += 1;
    a2 += 1;
    a3 += 1;
    a4 = false;
    a5 += 0.25;
    a7 = null;
    a9 += 2;
    a10 += 3;
    a8 += 1;
    if (!a4 and a7 == null and a5 > 6.0 and a6[2] == 7 and a8 == 10) {
        return @intCast(a1 +% a9 +% a10 +% @as(u32, @intCast(a2 & 0xFF)));
    }
    return 0;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    // a1=1+9+1=11, a9=11, a10=13, a2=(2+10+1)&0xFF=13 -> 48
    if (rt.state.done != 48) return error.Want48;
}
