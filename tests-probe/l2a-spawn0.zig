// Expect: link succeeds + RUN=0 (the first L2a runtime ring: alloc -> first call -> yield -> state
// written back).
// Path: a zero-argument leaf spawn (handoff section 8, spawn0).
const std = @import("std");

z_fn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    _ = t;
}
