// A runtime loop switch whose prong captures the union payload. Sema materializes an operand
// alloc for this shape because the captured operand is not the dispatch condition (tag); the
// flat body keeps that alloc for prong capture loads and continue stores, while the head block
// parameter carries the tag and drives the switch. The result pins the capture/continue cycle.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const U = union(enum) { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn machine(init: U) u32 {
    var acc: u32 = 0;
    sw: switch (init) {
        .a => |x| {
            acc +%= x;
            continue :sw U{ .b = x + 1 };
        },
        .b => |y| {
            acc +%= y;
        },
    }
    @yield();
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, machine, .{U{ .a = 1 }});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != 3) return error.ValueMismatch,
        else => return error.NotDone,
    }
}
