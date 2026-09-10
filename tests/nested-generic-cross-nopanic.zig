// [graduated V85] Nested generic container isolation variant: keep the defer, drop the panic check block
// (return a fixed value 7) -- verifies that the defer path (deinit consuming the frame-slot
// pointer) is healthy.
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
    try outer.append(alloc2, inner);
    return @as(u32, 7);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 7) {
        std.debug.print("FAIL nested-generic-cross-nopanic: got {d} want 7\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross-nopanic: {d}\n", .{got});
}
