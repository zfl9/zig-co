const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn counter(limit: u32) u32 {
    var i: u32 = 0;
    while (i < limit) : (i += 1) _ = @yield();
    return limit;
}

// Every arm spawns, each with a value only that arm passes, so the driver proves two things at
// once: the spawn expansion reached the case bodies, and the payload it wrote back kept the arms
// it was not rewriting (a dropped arm would fail to match at runtime, a corrupted one would hand
// back another arm's value).
fn drive(which: u32) !u32 {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const task = switch (which) {
        0 => try @spawn(alloc, counter, .{@as(u32, 1)}),
        1, 2 => try @spawn(alloc, counter, .{@as(u32, 2)}),
        3...5 => try @spawn(alloc, counter, .{@as(u32, 3)}),
        else => try @spawn(alloc, counter, .{@as(u32, 4)}),
    };
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .done) return error.WantDone;
    return task.state.done;
}

pub fn main() !void {
    const cases = [_]u32{ 0, 1, 2, 3, 4, 5, 9 };
    const wants = [_]u32{ 1, 2, 2, 3, 3, 3, 4 };
    for (cases, wants) |which, want| {
        const got = try drive(which);
        if (got != want) return error.WantArmValue;
    }
    std.debug.print("ok: spawn in switch arm\n", .{});
}
