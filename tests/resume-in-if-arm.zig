// Control for `tests/resume-in-switch-arm.zig`: the same resume sites, one per cond arm of an `if`.
// The drive search reaches cond arms, so this lowers and runs -- which is what makes the switch-arm
// case a statement about switch arms rather than about arms in general.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

zfn counter(limit: u32) void {
    var i: u32 = 0;
    while (i < limit) : (i += 1) {
        _ = @yield();
    }
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, counter, .{3});
    defer settle_and_free(task, alloc);
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        if (i == 0) {
            @resume(task, .{});
        } else {
            @resume(task, .{});
        }
    }
    std.debug.assert(task.state == .done);
    std.debug.print("resume-in-if-arm ok\n", .{});
}
