// An explicit-type const binding of a catch-unwrapped result plus a cross-suspend use.
// In AstGen a const inside a z_fn always takes the alloc+store slow path (the is_z_fn flag),
// which lets it flow into the existing explicit-type local promotion chain and get a frame slot.
const std = @import("std");
z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}
z_fn chef(n: u32) u32 {
    // an explicit-type const binding of a catch-unwrapped result, used across a suspend
    const b: u32 = z_call maybe(n) catch 7;
    const w: u32 = b * 2;
    @yield();
    return b + w;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // maybe(5)=10 succeeds -> b=10, w=20 -> 30
    const rt = try @spawn(alloc, chef, .{5});
    var sig: u8 = undefined;
    while (true) { sig = @resume(rt); if (sig == 1) break; }
    if (rt.result != 30) std.debug.panic("want 21, got {d}", .{rt.result});
    // maybe(20) -> error.TooBig -> catch 7 -> b=7, w=14 -> 21
    const rt2 = try @spawn(alloc, chef, .{20});
    while (true) { sig = @resume(rt2); if (sig == 1) break; }
    if (rt2.result != 21) std.debug.panic("want 36, got {d}", .{rt2.result});
}
