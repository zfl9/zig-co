// error: a recursive z_fn (a z_call to itself) -- the frame type is synthesized at declaration time
// and embeds
//        the children union, so the recursive target frame is itself: an infinitely sized recursive type
//        that cannot be synthesized; it must be rejected gracefully, never crash.
//
// A recursive z_fn (a z_call to itself): the frame type is synthesized at declaration time and
// embeds the children
// union (the frame of every z_call target), so the recursive target frame is itself: an infinitely sized
// recursive type that cannot be synthesized at declaration time
// It must be rejected gracefully (a friendly compile-time message such as "dependency loop
// detected"), never crash
const std = @import("std");

z_fn fact(n: u32, acc: u32) u32 {
    if (n == 0) return acc;
    if (n == 1) return acc;
    const r = z_call fact(n - 1, acc * n);
    @yield();
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, fact, .{4, 1});
    _ = rt;
}