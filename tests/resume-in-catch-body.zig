// A `@resume` whose AIR instruction lands directly in a catch body. `catch` lowers as an `is_err`
// cond whose arms hold the handler, so this exercises a cond arm -- the container the drive search
// does reach -- and it is the positive contrast to the switch-arm pair: the container shape is not
// the mechanism, the switch arm is. Exactly two resumes must reach the lowered zfn (the second catch body
// must not run, because `boom(false)` does not fail), so the completion assert fails if either side
// is wrong.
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

fn boom(fail: bool) !void {
    if (fail) return error.Nope;
}

fn drive(fail: bool) !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, counter, .{2});
    defer settle_and_free(task, alloc);
    boom(fail) catch {
        @resume(task, .{});
    };
    boom(!fail) catch {
        @resume(task, .{});
    };
    @resume(task, .{});
    std.debug.assert(task.state == .done);
}

pub fn main() !void {
    try drive(true);
    std.debug.print("resume-in-catch-body ok\n", .{});
}
