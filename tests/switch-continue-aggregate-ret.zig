const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = [2]u32;
    pub const ResumeArg = void;
};

const State = enum { start, done };

// The same construct with no parameter and no local, and a composite result: the dispatch slot
// shares the frame with the result location.
zfn machine() [2]u32 {
    sw: switch (@as(State, .start)) {
        .start => continue :sw .done,
        .done => {},
    }
    @yield();
    return .{ 7, 9 };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    const done = task.state.done;
    if (done[0] != 7 or done[1] != 9) return error.SnapshotViolation;
}
