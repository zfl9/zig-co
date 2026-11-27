const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const State = enum { a, b, done };

// Two loop switches in one body: the inner one's cases re-dispatch the inner switch and then hand
// control to the outer one, so each switch needs its own head label and operand slot.
zfn machine(n: u32) u32 {
    var acc: u32 = n;
    outer: switch (@as(State, .a)) {
        .a => {
            inner: switch (@as(State, .a)) {
                .a => {
                    acc +%= 1;
                    continue :inner .b;
                },
                .b => {
                    acc *%= 2;
                    continue :inner .done;
                },
                .done => {},
            }
            continue :outer .b;
        },
        .b => {
            acc +%= 10;
            continue :outer .done;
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
    const root = try @spawn(alloc, machine, .{3});
    defer root.free(alloc);
    while (root.state == .yielded) @resume(root, .{});
    // 3 -> inner: +1 -> 4 -> *2 -> 8 -> outer: +10 -> 18.
    if (root.state.done != 18) return error.SnapshotViolation;
}
