const std = @import("std");
// Combined: a cross-suspend variable (frame locals) plus two z_call plus z_yield mixed
z_fn leaf_a(v: u32) u32 {
    @yield();
    return v + 1;
}
z_fn leaf_b(v: u32) u32 {
    @yield();
    @yield();
    return v * 2;
}
z_fn parent() u32 {
    var acc: u32 = 100;         // frame locals slot (across a suspend)
    const r1 = z_call leaf_a(10); // the z_call result is bound first (it does not cross)
    acc += r1;                  // 111 (the acc read is after the z_call, it does not cross a suspend)
    @yield();                // suspend (acc crosses the suspend: a frame slot)
    const r2 = z_call leaf_b(20);
    acc += r2;                  // 151
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    if (rt.result != 151) @panic("value mismatch");
}
