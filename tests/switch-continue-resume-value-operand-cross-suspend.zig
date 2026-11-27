// A resume value that reaches the dispatch one suspension later cannot be read out of the task
// payload: the next resume overwrites it, so the first value takes the frame slot the resume value
// save fills. The second yield's value is discarded, so it takes the direct placement; the aggregated
// `resume-value-placement` line is `direct=1 frame=1`. The second resume argument differs from the
// first on purpose: a payload read of the first value would re-dispatch `.start` and never finish.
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
            const v = @yield();
            _ = @yield();
            continue :sw v;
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
    if (task.state != .yielded) return error.WantYield1;
    @resume(task, .done);
    if (task.state != .yielded) return error.WantYield2;
    @resume(task, .start);
    switch (task.state) {
        .done => |value| if (value != 1) return error.BadResult,
        else => return error.WantDone,
    }
}
