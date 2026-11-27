// Expect: link succeeds + RUN=0 (if-cond block regression: the dangling slice case; the body must
// be re-fetched after extra reallocation when splicing).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

zfn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t = try @spawn(gpa.allocator(), leaf, .{});
    defer t.free(gpa.allocator());
    if (t.state == .yielded) {}
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
}
