const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v; }
z_fn worker(n: u32) u32 {
    const v = n;
    {
        const v_in = v + 1;
        _ = z_call leaf(v_in);
        if (v_in != n + 1) @panic("inner");
    }
    const w = v + 10;
    _ = z_call leaf(w);
    return w;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 5)});
    while (@resume(rt) != 1) {}
    if (rt.result != 15) @panic("want 15");
}
