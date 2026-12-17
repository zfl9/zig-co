const std = @import("std");
const Heap = @import("lib/Heap.zig");

const State = enum { start, done };

pub const ZContext = struct {
    pub const Result = State;
    pub const ResumeArg = void;
};

var picks: u32 = 0;

// The leaf whose result becomes the new switch operand: it suspends before answering, so the
// operand is a call result crossing a suspension.
zfn pick(x: u32) State {
    picks += 1;
    @yield();
    return @enumFromInt(x);
}

// The dispatch operand is that call site's result: the case hands the switch whatever the callee
// returned, which is what ends the loop. The result is read from its caller-side `.stack` slot
// (`call-result-placement` reports `stack=1`), and `switch_dispatch` stores the loaded phase into
// the loop-switch operand slot before jumping back to the head, which reloads and dispatches it.
zfn machine() State {
    sw: switch (@as(State, .start)) {
        .start => {
            continue :sw (zcall pick(1));
        },
        .done => {},
    }
    return .done;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (picks != 1) return error.SnapshotViolation;
    if (task.state.done != .done) return error.SnapshotViolation;
}
