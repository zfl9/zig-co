// A labeled loop switch used as a valued expression: the outer `.block(u32)` has its own
// materialized join label, while the loop-switch head has a second block-parameter label of the
// switch operand type. `continue :sw` branches to the inner head with the next State operand;
// valued `break :sw` branches to the outer join with the u32 result. The outer result crosses the
// yield below, so it takes the frame slot while the head stays direct; both kinds of break value
// and the continue re-dispatch are observed at runtime.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const State = enum { a, b, done };

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn machine(init: State) u32 {
    const out = sw: switch (init) {
        .a => continue :sw .b,
        .b => break :sw @as(u32, 7),
        .done => break :sw @as(u32, 9),
    };
    @yield();
    return out;
}

fn settle(alloc: std.mem.Allocator, init: State) !u32 {
    const task = try @spawn(alloc, machine, .{init});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    return switch (task.state) {
        .done => |value| value,
        else => error.NotDone,
    };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    if (try settle(alloc, .a) != 7) return error.ContinueBreakMismatch;
    if (try settle(alloc, .b) != 7) return error.BreakBMismatch;
    if (try settle(alloc, .done) != 9) return error.BreakDoneMismatch;
}
