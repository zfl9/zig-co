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

// The resumes sit in the arms of a runtime switch, so the drive expansion has to find a
// z instruction inside a case body and write that body back. The arms differ in shape on
// purpose -- one item, an item list, a range, the else body -- because the write-back
// re-serializes the whole switch payload: an arm whose items or ranges were dropped would stop
// matching, and one whose body was lost would never resume its task.
fn drive(which: u32) !u32 {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const task = try @spawn(alloc, counter, .{@as(u32, 3)});
    defer task.free(alloc);
    switch (which) {
        0 => @resume(task, .{}),
        1, 2 => @resume(task, .{}),
        3...5 => @resume(task, .{}),
        else => @resume(task, .{}),
    }
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .done) return error.WantDone;
    return task.state.done;
}

pub fn main() !void {
    const cases = [_]u32{ 0, 1, 2, 3, 4, 5, 9 };
    for (cases) |which| {
        const got = try drive(which);
        if (got != 3) return error.WantThreeRounds;
    }
    std.debug.print("ok: resume in switch arm\n", .{});
}
