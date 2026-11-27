// Expect: link succeeds, RUN=0 (the minimal compositor pure-forwarding ring: drive -> leaf yield ->
// resume chain -> done).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

zfn leaf(a: u32) void {
    _ = a;
    @yield();
}

zfn comp() void {
    zcall leaf(41);
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t = try @spawn(gpa.allocator(), comp, .{});
    defer t.free(gpa.allocator());
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
}
