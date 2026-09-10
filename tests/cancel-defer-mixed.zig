const std = @import("std");
// Cancel propagation interleaved with defer: cancel during the suspend -> after the z_call resumes
// it checks canceled ->
// finishes early (the cancel path is the done tail; the defer runs on the completion path)
z_fn leaf() u32 {
    @yield();
    return 7;
}
z_fn worker() u32 {
    defer std.debug.print("d1 ", .{});
    const r = z_call leaf();
    defer std.debug.print("d2 ", .{});
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    @cancel(rt);
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt); // the cancel path converges to done
    if (@resume(rt) != 1) @panic("ldone broken");
}