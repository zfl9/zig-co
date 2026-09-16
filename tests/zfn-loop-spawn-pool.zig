// [R2] Task pool inside a compositor: the actor spawns a leaf per loop iteration, drives each one
// with @resume and aggregates the results. The body has neither a z_call nor an @yield of its own,
// so it qualifies as a z_fn through its @spawn alone, and both halves of the drive sit deeper in
// the body than the marker search used to look. Assertion: (1+2+3+4)*10 = 100.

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
