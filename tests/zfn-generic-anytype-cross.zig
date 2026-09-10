const std = @import("std");
// A z_fn anytype parameter -- deduplicated by concrete type (u32 versus f64 get independent
// instantiations; @TypeOf returns)
// Coverage: an unfilled synth_map for a param_anytype instantiation, comptime_args dedup, the
// PerThread placeholder, zReload types
z_fn f(val: anytype) @TypeOf(val) {
    @yield();
    return val;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{@as(u32, 7)});
    while (@resume(r1) != 1) {}
    if (r1.result != 7) @panic("u32 fail");
    const r2 = try @spawn(a, f, .{@as(f64, 3.5)});
    while (@resume(r2) != 1) {}
    if (r2.result != 3.5) @panic("f64 fail");
}
