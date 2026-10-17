const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const State = enum { start, spin, done };

// The suspension sits inside a loop-switch case body, so the run that resumes into that case
// reaches the re-dispatch in a later run than the head: the operand slot has to cross the run
// boundary, not just the back edge.
z_fn machine() u32 {
    var acc: u32 = 1;
    sw: switch (@as(State, .start)) {
        .start => continue :sw .spin,
        .spin => {
            _ = @yield();
            acc +%= 10;
            continue :sw .done;
        },
        .done => {},
    }
    return acc;
}

// The canceled variant: the same case body observes the cancel flag and leaves the loop for good,
// so the resumed run unwinds instead of re-dispatching.
z_fn canceling() u32 {
    sw: switch (@as(State, .start)) {
        .start => continue :sw .spin,
        .spin => {
            _ = @yield();
            if (@task().canceling) return 0;
            continue :sw .done;
        },
        .done => {},
    }
    return 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{});
    if (root.state != .yielded) return error.SnapshotViolation;
    @resume(root, .{});
    if (root.state.done != 11) return error.SnapshotViolation;

    const victim = try @spawn(alloc, canceling, .{});
    @cancel(victim, .{});
    while (victim.state == .yielded) @resume(victim, .{});
    switch (victim.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
}
