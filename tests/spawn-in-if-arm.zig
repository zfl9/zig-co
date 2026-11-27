// Control for `tests/spawn-in-switch-arm.zig`: the same two spawns, one per cond arm of an `if`.
// The z instruction search reaches cond arms, so this lowers and runs -- which is what makes the switch-arm
// case a statement about switch arms rather than about arms in general.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};

zfn counter(limit: u32) void {
    _ = limit;
    @yield();
}

fn drive(which: u32) !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = if (which == 0)
        try @spawn(alloc, counter, .{1})
    else
        try @spawn(alloc, counter, .{2});
    defer settle_and_free(task, alloc);
    @resume(task, {});
    std.debug.assert(task.state == .done);
}

pub fn main() !void {
    try drive(1);
    std.debug.print("spawn-in-if-arm ok\n", .{});
}
