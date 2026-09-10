// Expect: link succeeds, RUN=0 (two spawn instances; the instance R falls back three levels via
// generic_owner, T1).
// Note: comptime params must be passed positionally with the tuple (a single-arg instantiation
// `gen(u32)` is rejected upstream too, see anchor-generic-positional-args).
const std = @import("std");

z_fn gen(comptime T: type, v: T) void {
    _ = v;
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t1 = try @spawn(gpa.allocator(), gen, .{ u32, @as(u32, 1) });
    const t2 = try @spawn(gpa.allocator(), gen, .{ i64, @as(i64, 2) });
    _ = .{ t1, t2 };
}
