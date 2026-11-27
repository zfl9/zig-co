// A derived access in a loop body is carried to the next iteration by the back edge, so it can run
// after the iteration's suspension even though its linear segment matches the local's definition.
// The local must be promoted for the loop-carried clause, not merely for a segment mismatch.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn loopDerived() u32 {
    var values: [2]u32 = .{ 1, 2 };
    for (0..3) |round| {
        const p = &values[round & 1];
        p.* += 1;
        _ = @yield();
    }
    return values[0] * 100 + values[1];
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const t = try @spawn(alloc, loopDerived, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |value| if (value != 303) @panic("loop-carried derived address"),
        else => @panic("task did not finish"),
    }
}
