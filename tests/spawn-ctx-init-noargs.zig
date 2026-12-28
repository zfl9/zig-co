// An `init` that takes nothing beyond its receiver still makes the fourth `@spawn` argument
// mandatory: the spawn site writes the explicit empty tuple `.{}`. The zfn reads the field on its
// very first drive, which only ever sees the constructed value because the hook runs in the spawn
// prologue, ahead of the first drive that reaches a lowered body.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    counter: u32,
    pub const Result = void;
    pub const ResumeArg = void;

    pub fn init(self: *@This()) void {
        self.counter = 7;
    }
};

var seen_explicit: u32 = 0;

zfn explicit_tuple() void {
    seen_explicit = @task().ctx.counter;
    @yield();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const first = try @spawn(alloc, explicit_tuple, .{}, .{});
    defer first.free(alloc);
    if (seen_explicit != 7) return error.ExplicitTupleNotConstructed;
    if (first.ctx.counter != 7) return error.HeadNotConstructed;
    while (first.state == .yielded) @resume(first, {});
}
