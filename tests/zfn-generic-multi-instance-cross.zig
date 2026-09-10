const std = @import("std");
// Multiple instantiations of a generic z_fn dedup -- after deduplicating different T, f64=0
// (comptime_args layout plus binding)
// Coverage: the same z_fn gen(comptime T, v:T) T instantiated first with u32 then with f64 (dedup)
z_fn gen(comptime T: type, v: T) T {
    @yield();
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa_alloc = gpa.allocator();
    const r1 = try @spawn(gpa_alloc, gen, .{ u32, @as(u32, 42) });
    while (@resume(r1) != 1) {}
    if (r1.result != 42) @panic("u32 want 42");
    const r2 = try @spawn(gpa_alloc, gen, .{ f64, @as(f64, 3.5) });
    while (@resume(r2) != 1) {}
    if (r2.result != 3.5) @panic("f64 want 3.5");
}
