// [graduated V85] Nested generic container isolation variant: drop the defer, keep the panic check block
// (the outer.items[0] access) -- verifies that the append-copied value is healthy without a defer path.
// inner appends an element and is then captured by outer; expect 42 (6*7).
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
    var inner: std.ArrayList(u8) = .empty;
    try inner.append(alloc2, 6);
    try outer.append(alloc2, inner);
    return @intCast(outer.items[0].items[0] * 7);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL nested-generic-cross-nodefer: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross-nodefer: {d}\n", .{got});
}
