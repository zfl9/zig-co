// An `init` that takes nothing beyond its receiver: the fourth argument may be written as an
// empty tuple or left out, and both mean the same call. Each zfn reads the field on its very
// first drive, which only ever sees the constructed value because the hook runs in the spawn
// prologue, ahead of the first drive that reaches a lowered body.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    counter: u32,
    pub const Result = void;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This()) void {
        self.counter = 7;
    }
};

var seen_explicit: u32 = 0;
var seen_omitted: u32 = 0;

zfn explicit_tuple() void {
    seen_explicit = @task().ctx.counter;
    _ = @yield();
}

zfn omitted_tuple() void {
    seen_omitted = @task().ctx.counter;
    _ = @yield();
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const first = try @spawn(gpa, explicit_tuple, .{}, .{});
    defer first.free(gpa);
    const second = try @spawn(gpa, omitted_tuple, .{});
    defer second.free(gpa);
    if (seen_explicit != 7) return error.ExplicitTupleNotConstructed;
    if (seen_omitted != 7) return error.OmittedArgumentNotConstructed;
    if (first.ctx.counter != 7 or second.ctx.counter != 7) return error.HeadNotConstructed;
    while (first.state == .yielded) @resume(first, .{});
    while (second.state == .yielded) @resume(second, .{});
}
