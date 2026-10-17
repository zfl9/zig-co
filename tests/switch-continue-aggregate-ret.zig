const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = [2]u32;
    pub const ResumeArg = struct {};
};

const State = enum { start, done };

// The same construct with no parameter and no local, and a composite result: the dispatch slot
// shares the frame with the result location.
z_fn machine() [2]u32 {
    sw: switch (@as(State, .start)) {
        .start => continue :sw .done,
        .done => {},
    }
    _ = @yield();
    return .{ 7, 9 };
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{});
    while (root.state == .yielded) @resume(root, .{});
    const done = root.state.done;
    if (done[0] != 7 or done[1] != 9) return error.SnapshotViolation;
}
