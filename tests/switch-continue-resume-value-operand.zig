// A `continue :sw @yield()` hands the switch the resume value of that same yield. The driver writes
// the argument into the `.resuming` payload before dispatching, so the read that follows the resume
// is the value itself and needs no slot: `resume-value-placement` reports `direct=1`, and the dispatch
// stores it into the loop-switch slot. The assertion pins that the case the switch takes is the one
// the argument names.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = State;
};

const State = enum { start, done };

zfn machine() u32 {
    sw: switch (@as(State, .start)) {
        .start => {
            continue :sw @yield();
        },
        .done => {},
    }
    return 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer settle_and_free(task, alloc);
    if (task.state != .yielded) return error.WantYield;
    @resume(task, .done);
    switch (task.state) {
        .done => |value| if (value != 1) return error.BadResult,
        else => return error.WantDone,
    }
}
