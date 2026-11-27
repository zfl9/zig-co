const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const State = enum { a, b, done };

// One switch with both exits: a case can re-dispatch with a fresh operand, and a case can leave the
// loop switch outright. The two exits share the switch, so each has to land where it belongs.
zfn machine(n: u32) u32 {
    var acc: u32 = n;
    sw: switch (@as(State, .a)) {
        .a => {
            acc +%= 1;
            if (acc == 2) break :sw;
            continue :sw .b;
        },
        .b => {
            acc *%= 3;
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
    // The break path: 1 -> 2 -> out of the switch.
    const left = try @spawn(alloc, machine, .{1});
    defer settle_and_free(left, alloc);
    if (left.state != .yielded) return error.SnapshotViolation;
    @resume(left, .{});
    if (left.state.done != 2) return error.SnapshotViolation;
    // The re-dispatch path: 0 -> 1 -> 3 -> out of the switch.
    const redone = try @spawn(alloc, machine, .{0});
    defer settle_and_free(redone, alloc);
    if (redone.state != .yielded) return error.SnapshotViolation;
    @resume(redone, .{});
    if (redone.state.done != 3) return error.SnapshotViolation;
}
