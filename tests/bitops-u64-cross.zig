const std = @import("std");
z_fn leaf(v: u64) u64 { @yield(); return v; }
z_fn worker() u64 {
    var m: u64 = 0xF0F0_F0F0_F0F0_F0F0;
    m ^= z_call leaf(0xFFFF_0000_0000_FFFF);
    @yield();
    return @popCount(m) +% (@as(u64, @ctz(m)) & 63);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    // m = 0x0F0FF0FF_F0FF0F0F ; just sanity non-zero
    if (rt.result == 0) @panic("want nonzero");
}
