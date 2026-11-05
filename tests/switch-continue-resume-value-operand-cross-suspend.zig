// A resume value that reaches the dispatch one suspension later cannot be read out of the task
// payload: the next resume overwrites it, so the value takes the frame slot the resume value save
// fills (`resume-value-placement` reports `direct=0 frame=1`). The second resume argument differs
// from the first on purpose: a payload read would re-dispatch `.start` and never finish.
const std = @import("std");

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
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{});
    if (root.state != .yielded) return error.WantYield1;
    @resume(root, .done);
    if (root.state != .yielded) return error.WantYield2;
    @resume(root, .start);
    switch (root.state) {
        .done => |value| if (value != 1) return error.BadResult,
        else => return error.WantDone,
    }
}
