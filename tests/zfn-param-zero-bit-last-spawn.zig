// A single-valued parameter in the last position: there is no parameter behind it to shift, so this
// shape was correct by accident under the old slot arithmetic. It is pinned so the fix cannot start
// reserving a slot for the trailing empty struct.
// Coverage: the frame carries the program counter and one u32 slot, no slot for the last parameter.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

zfn tailEmpty(x: u32, e: Empty) u32 {
    _ = @yield();
    _ = e;
    return x + 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t = try @spawn(a, tailEmpty, .{ 10, Empty{} });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 11) return error.Want11;
}
