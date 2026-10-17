const std = @import("std");

const State = enum { start, done };

pub const ZTaskContext = struct {
    pub const Result = State;
    pub const ResumeArg = struct {};
};

var picks: u32 = 0;

// The leaf whose result becomes the new switch operand: it suspends before answering, so the
// operand is a station result crossing a suspension.
z_fn pick(x: u32) State {
    picks += 1;
    _ = @yield();
    return @enumFromInt(x);
}

// The dispatch operand is that station's result: the case hands the switch whatever the child
// returned, which is what ends the loop.
z_fn machine() State {
    sw: switch (@as(State, .start)) {
        .start => {
            continue :sw (z_call pick(1));
        },
        .done => {},
    }
    return .done;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{});
    while (root.state == .yielded) @resume(root, .{});
    if (picks != 1) return error.SnapshotViolation;
    if (root.state.done != .done) return error.SnapshotViolation;
}
