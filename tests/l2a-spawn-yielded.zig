// Expect: link succeeds + RUN=0 (the first call must yield; the actor exercises the yield path; no
// no deinit check before the task free path).
const std = @import("std");

z_fn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    if (t.state != .yielded) return error.WrongState;
}
