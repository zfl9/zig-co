// Expect: link succeeds, RUN=0 (two spawn instances; the instance R falls back three levels via
// generic_owner).
// Note: comptime params must be passed positionally with the tuple (a single-arg instantiation
// `gen(u32)` is rejected upstream too, see anchor-generic-positional-args).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

zfn gen(comptime T: type, v: T) void {
    _ = v;
    @yield();
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t1 = try @spawn(gpa.allocator(), gen, .{ u32, @as(u32, 1) });
    defer t1.free(gpa.allocator());
    const t2 = try @spawn(gpa.allocator(), gen, .{ i64, @as(i64, 2) });
    defer t2.free(gpa.allocator());
    _ = .{ t1, t2 };
    @cancel(t1, {});
    while (t1.state == .yielded) @resume(t1, {});
    @cancel(t2, {});
    while (t2.state == .yielded) @resume(t2, {});
}
