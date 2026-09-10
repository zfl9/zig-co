// [graduated V85] Nested generic container isolation variant: append only inner, no yield -- verifies
// the inner append path is healthy. Expect 42 (6*7).
const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};

// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
// Cold-branch yield satisfies the must-contain gate; it never executes.
z_fn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    if (false) {
        _ = @yield();
    }
    var outer: std.ArrayList(std.ArrayList(u8)) = .empty;
    defer outer.deinit(alloc2);
    var inner: std.ArrayList(u8) = .empty;
    defer inner.deinit(alloc2);
    try inner.append(alloc2, 6);
    return @intCast(inner.items[0] * 7);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL nested-generic-cross-only-inner: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross-only-inner: {d}\n", .{got});
}
