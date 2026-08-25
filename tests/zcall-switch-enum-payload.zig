const std = @import("std");
// switch over tagged union with payload capture, z_call inside prong + across suspend
const Ev = union(enum) { inc: u32, nop };
z_fn leaf(v: u32) u32 { @yield(); return v * 3; }
z_fn worker(e: Ev) u32 {
    var r: u32 = 0;
    switch (e) {
        .inc => |x| { r = z_call leaf(x); },
        .nop => { r = 7; },
    }
    const out = z_call leaf(r);
    return out;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{Ev{ .inc = 4 }});
    while (@resume(rt) != 1) {}
    if (rt.result != 36) @panic("want 36");
}
