// Root module of the two-module context probe: it drives a z_fn declared in another module, and
// that module declares a ZTaskContext of its own. Both bodies emit a terminal sequence, so both
// resolve a terminal hook; the expected output is this file's hook twice.
const std = @import("std");
const b = @import("b");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn on_finish(self: *@This(), task: *@Task()) void {
        std.debug.print("hook=A\n", .{});
        _ = self;
        _ = task;
    }
};

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), b.driver_b, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 5) return error.BadResult;
}
