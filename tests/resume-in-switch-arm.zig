const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn counter(limit: u32) u32 {
    var i: u32 = 0;
    while (i < limit) : (i += 1) _ = @yield();
    return limit;
}

// The resumes sit in the arms of a runtime switch, so the drive expansion has to find a
// pseudo-instruction inside a case body and write that body back. The arms differ in shape on
// purpose -- one item, an item list, a range, the else body -- because the write-back
// re-serializes the whole switch payload: an arm whose items or ranges were dropped would stop
// matching, and one whose body was lost would never resume its task.
fn drive(which: u32) !u32 {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa_state.allocator();
    const rt = try @spawn(alloc, counter, .{@as(u32, 3)});
    switch (which) {
        0 => @resume(rt, .{}),
        1, 2 => @resume(rt, .{}),
        3...5 => @resume(rt, .{}),
        else => @resume(rt, .{}),
    }
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .done) return error.WantDone;
    return rt.state.done;
}

pub fn main() !void {
    const cases = [_]u32{ 0, 1, 2, 3, 4, 5, 9 };
    for (cases) |which| {
        const got = try drive(which);
        if (got != 3) return error.WantThreeRounds;
    }
    std.debug.print("ok: resume in switch arm\n", .{});
}
