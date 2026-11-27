const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const State = enum { start, spin, done };

// The suspension sits inside a loop-switch case body, so the segment that resumes into that case
// reaches the re-dispatch in a later segment than the head. The slot itself still only spans the back
// edge: the re-dispatch stores the next operand in the resumed segment and the head loads it there.
zfn machine() u32 {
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
// so the resumed segment unwinds instead of re-dispatching.
zfn canceling() u32 {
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer task.free(alloc);
    if (task.state != .yielded) return error.SnapshotViolation;
    @resume(task, .{});
    if (task.state.done != 11) return error.SnapshotViolation;

    const victim = try @spawn(alloc, canceling, .{});
    defer victim.free(alloc);
    @cancel(victim, .{});
    while (victim.state == .yielded) @resume(victim, .{});
    switch (victim.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
}
