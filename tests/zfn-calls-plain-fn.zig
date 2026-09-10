const std = @import("std");
// A z_fn internally calling an ordinary function (no suspend): the legal use is for the ordinary
// call result to be used only inside the same segment
// (using it across segments triggers the pitfall check: the value has no frame slot or reload
// mechanism, so replay cannot restore it)
fn helper(x: u32) u32 {
    return x * 3;
}
z_fn worker() u32 {
    const a0 = helper(4);
    std.debug.print("{d} ", .{a0}); // used inside segment 0
    @yield();
    const a1 = helper(5);
    std.debug.print("{d} ", .{a1}); // used inside segment 1
    @yield();
    return helper(6); // used inside segment 2
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        if (sig == 1) break;
        n += 1;
    }
    std.debug.print("t:{d}{d}\n", .{ n, sig }); // spawn consumes suspend 1, n=1
    if (rt.result != 18) @panic("value mismatch");
}
