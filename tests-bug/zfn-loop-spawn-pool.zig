// [R2 graduated] @spawn a subtask inside a loop in a z_fn (the task-pool pattern) --
// spawn N leaves in a loop, resume them one by one and aggregate the results. It once crashed with
// the loop+call bug;
// PASS after the fix. sum = (1+2+3+4)*10 = 100.

const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};

// Both spawn targets must equal the unit's root type, so the leaf carries the same error union.
z_fn leaf(v: u32) error{OutOfMemory}!u32 {
    _ = @yield();
    return v * 10;
}

// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
z_fn mid(gpa: std.mem.Allocator, n: u32) error{OutOfMemory}!u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const rt = try @spawn(gpa, leaf, .{i + 1});
        while (rt.state == .yielded) @resume(rt, .{});
        sum += try rt.state.done;
    }
    return sum;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{ gpa, 4 });
    while (rt.state == .yielded) @resume(rt, .{});
    // sum = (1+2+3+4)*10 = 100
    const got: u32 = try rt.state.done;
    if (got != 100) std.debug.panic("sum want 100, got {d}", .{got});
    std.debug.print("ok: {d}\n", .{got});
}
