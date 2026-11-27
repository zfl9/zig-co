const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const State = enum { start, middle, done };

// A state machine whose cases hand control to another case with a fresh operand, with one user
// parameter: the switch keeps that operand in a frame slot, and every `continue :label` stores the
// next one there before jumping back to the head.
zfn machine(n: u32) u32 {
    var acc: u32 = n;
    sw: switch (@as(State, .start)) {
        .start => {
            acc +%= 1;
            continue :sw .middle;
        },
        .middle => {
            acc *%= 2;
            continue :sw .done;
        },
        .done => {},
    }
    _ = @yield();
    return acc;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{21});
    defer root.free(alloc);
    while (root.state == .yielded) @resume(root, .{});
    // 21 (param) -> +1 -> 22 -> *2 -> 44.
    if (root.state.done != 44) return error.SnapshotViolation;
}
