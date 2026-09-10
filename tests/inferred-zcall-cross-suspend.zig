const std = @import("std");
// An inferred-type var binding a z_call result, used across a suspend: the V69 replay layer already
// handles it
// (the replay garbage read that expect-fail once feared no longer occurs -- boundary reload and
// promotion take over);
// this case verifies that the accumulation is correct after crossing two segments.
z_fn leaf() u32 {
    @yield();
    return 5;
}
z_fn worker() u32 {
    var a = z_call leaf();
    a += 1;
    @yield();
    return a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt);
    if (@resume(rt) != 1) @panic("ldone broken");
    if (rt.result != 6) @panic("want inferred z_call var a=5+1=6 across suspend");
    std.debug.print("ok {d}\n", .{rt.result});
}