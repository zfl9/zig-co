const std = @import("std");
// plain callback across a suspend
// Inside a z_fn, const cb = S.f is bound, then @yield, then a call; verifies function pointers and
// container methods across segments through a frame slot.
const S = struct {
    fn add(a: u32, b: u32) u32 { return a + b; }
};
z_fn worker() u32 {
    const cb = S.add;
    const x: u32 = 3;
    @yield();
    return cb(x, 4);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    if (rt.result != 7) @panic("callback cross fail");
}
