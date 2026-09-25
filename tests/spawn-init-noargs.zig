// An `init` that takes nothing beyond its receiver: the fourth argument may be written as an
// empty tuple or left out, and both mean the same call. Each actor reads the field on its very
// first run, which only ever sees the constructed value because the hook runs in the spawn
// prologue, ahead of the first drive that reaches an actor body.
const std = @import("std");

pub const ztask_traits = struct {
    counter: u32,
    pub const Result = void;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This()) void {
        self.counter = 7;
    }
};

var seen_explicit: u32 = 0;
var seen_omitted: u32 = 0;

z_fn explicit_tuple() void {
    seen_explicit = @task().userdata.counter;
    _ = @yield();
}

z_fn omitted_tuple() void {
    seen_omitted = @task().userdata.counter;
    _ = @yield();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const first = try @spawn(gpa, explicit_tuple, .{}, .{});
    const second = try @spawn(gpa, omitted_tuple, .{});
    if (seen_explicit != 7) return error.ExplicitTupleNotConstructed;
    if (seen_omitted != 7) return error.OmittedArgumentNotConstructed;
    if (first.userdata.counter != 7 or second.userdata.counter != 7) return error.HeadNotConstructed;
    while (first.state == .yielded) @resume(first, .{});
    while (second.state == .yielded) @resume(second, .{});
}
