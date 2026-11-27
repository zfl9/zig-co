// A single-valued parameter *between* two runtime parameters. The slot cursor is independent of the
// declared argument position, so the first parameter keeps slot 0 and the second takes slot 1.
// Coverage: the parameter behind the empty struct must neither reuse the first slot nor read one
// past the frame.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

zfn middle(a: u32, e: Empty, b: u32) u32 {
    _ = @yield();
    _ = e;
    return a * 100 + b;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t = try @spawn(a, middle, .{ 3, Empty{}, 7 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 307) return error.Want307;
}
