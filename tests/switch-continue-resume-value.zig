const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

const State = enum { start, done };

// The dispatch plus a resume value read after a further suspension: the value needs the frame slot
// the resume value save fills, and the read after that suspension is what proves the slot survives it.
// The value is the *first* resume's argument: the second yield reads its own resume argument,
// which this body never looks at.
zfn machine() u32 {
    sw: switch (@as(State, .start)) {
        .start => continue :sw .done,
        .done => {},
    }
    const v = @yield();
    _ = @yield();
    return v;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        n += 1;
        @resume(task, if (n == 2) 41 else 7);
    }
    if (task.state.done != 7) return error.SnapshotViolation;
}
