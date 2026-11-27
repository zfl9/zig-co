// A loop-switch operand only has to survive the back edge inside one drive: the head stores the
// initial operand and every `switch_dispatch` stores the next one before jumping back, so the slot
// never has to outlive a suspension. The lowering puts it in an entry-zone alloca; this case
// suspends inside a case body and re-dispatches after the resume, so a slot that read a stale
// previous-drive address would land in the wrong case. `loop-switch-placement` reports the operand
// under `stack`; the placement-reach gate reads that line.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn machine() u32 {
    var acc: u32 = 0;
    var operand: u32 = 0;
    sw: switch (operand) {
        0 => {
            operand = 1;
            continue :sw operand;
        },
        1 => {
            _ = @yield();
            acc +%= 10;
            operand = 2;
            continue :sw operand;
        },
        2 => {
            _ = @yield();
            acc +%= 100;
            operand = 3;
            continue :sw operand;
        },
        3 => {
            acc +%= 1000;
        },
        else => unreachable,
    }
    return acc;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer settle_and_free(task, alloc);
    if (task.state != .yielded) return error.WantYield1;
    @resume(task, .{});
    if (task.state != .yielded) return error.WantYield2;
    @resume(task, .{});
    switch (task.state) {
        .done => |value| if (value != 1110) return error.BadResult,
        else => return error.WantDone,
    }
}
