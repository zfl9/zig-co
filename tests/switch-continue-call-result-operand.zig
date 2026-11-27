const std = @import("std");
const Heap = @import("lib/Heap.zig");

const State = enum { start, done };

pub const ZTaskContext = struct {
    pub const Result = State;
    pub const ResumeArg = struct {};
};

var picks: u32 = 0;

// The leaf whose result becomes the new switch operand: it suspends before answering, so the
// operand is a call result crossing a suspension.
zfn pick(x: u32) State {
    picks += 1;
    _ = @yield();
    return @enumFromInt(x);
}

// The dispatch operand is that call site's result: the case hands the switch whatever the callee
// returned, which is what ends the loop. The callee writes the loop switch's own slot -- the write the
// dispatch would make -- so `call-result-placement` reports `direct=1` and the re-dispatch is the
// jump alone; a safety check on the operand reads that same slot.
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{});
    defer root.free(alloc);
    while (root.state == .yielded) @resume(root, .{});
    if (picks != 1) return error.SnapshotViolation;
    if (root.state.done != .done) return error.SnapshotViolation;
}
