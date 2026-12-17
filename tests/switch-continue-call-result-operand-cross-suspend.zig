// A call result read after a second `zcall` crosses a suspension, so that result takes a frame
// slot; the second call's immediately consumed result takes the shared `.stack` slot. The
// `call-result-placement` line reports `stack=1 frame=1`, and `switch_dispatch` reads the framed
// value before storing it into the loop-switch slot. The value assertion is the harness guard, not
// the placement pin: a reissued stack alloca may still hold stale bytes, so the gate
// `placement-reach` pins the counts.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const State = enum { start, done };

zfn pick() State {
    @yield();
    return .done;
}

zfn spacer() u32 {
    @yield();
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
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer settle_and_free(task, alloc);
    if (task.state != .yielded) return error.WantYield1;
    @resume(task, {});
    if (task.state != .yielded) return error.WantYield2;
    @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != 1) return error.BadResult,
        else => return error.WantDone,
    }
}
