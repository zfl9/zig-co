const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const State = enum { start, middle, done };

// Same state machine as `switch-continue-param.zig`, with no user parameter: the local carries the
// running value instead, so the dispatch slot and the local slot are the only frame traffic.
zfn machine() u32 {
    var acc: u32 = 21;
    sw: switch (@as(State, .start)) {
        .start => {
            acc +%= 1;
            continue :sw .middle;
        },
        .middle => {
            acc *%= 2;
            continue :sw .done;
        },
        .done => {},
    }
    _ = @yield();
    return acc;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    // 21 (local) -> +1 -> 22 -> *2 -> 44.
    if (task.state.done != 44) return error.SnapshotViolation;
}
