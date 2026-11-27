// A call result that reaches the dispatch one suspension later (a second `zcall`) cannot live in the
// loop-switch slot: the entry zone reissues that alloca every drive, so a value the callee wrote in
// an earlier drive is gone. The result takes the frame slot (`call-result-placement` reports
// `direct=0 frame=1`), and the dispatch reads it there before storing it into the switch's slot.
// The value assertion is the harness guard, not the pin for the placement: a reissued stack alloca
// may still hold the bytes the first callee wrote, so a misplaced result can read back correctly. The
// placement itself is pinned by the `call-result-placement` count (gate `placement-reach`), which
// reports `direct=0 frame=1` for this shape.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const State = enum { start, done };

zfn pick() State {
    _ = @yield();
    return .done;
}

zfn spacer() u32 {
    _ = @yield();
    return 0;
}

zfn machine() u32 {
    sw: switch (@as(State, .start)) {
        .start => {
            const v = zcall pick();
            const w = zcall spacer();
            if (w != 0) return 2;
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
    @resume(task, .{});
    if (task.state != .yielded) return error.WantYield2;
    @resume(task, .{});
    switch (task.state) {
        .done => |value| if (value != 1) return error.BadResult,
        else => return error.WantDone,
    }
}
