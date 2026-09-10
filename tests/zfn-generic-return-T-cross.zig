const std = @import("std");
// A generic z_fn returning the generic T -- poison at declaration time, re-evaluated in synth_block
// at instantiation time
// Coverage: a single @spawn instantiation of z_fn gen(comptime T, v:T) T (it crashed with
// generic_poison before the fix)
z_fn gen(comptime T: type, v: T) T {
    @yield();
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa_alloc = gpa.allocator();
    const r1 = try @spawn(gpa_alloc, gen, .{ u32, @as(u32, 42) });
    while (@resume(r1) != 1) {}
    if (r1.result != 42) @panic("bad");
}
