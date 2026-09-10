// Expect: link succeeds + RUN=0 (if-cond block regression: the dangling slice case; the body must
// be re-fetched after extra reallocation when splicing).
const std = @import("std");

z_fn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    if (t.state == .yielded) {}
}
