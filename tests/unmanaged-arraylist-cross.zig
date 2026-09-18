// [V77] ArrayListUnmanaged append across a suspend (root-cause fix): one append before and one
// after the yield. The root cause is the same as container-readonly -- the V77 z_store_index fix.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// ArrayListUnmanaged (the 0.15 recommended form) append across a suspend.
// Expect: 42 (6*7).
// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
z_fn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var list: std.ArrayListUnmanaged(u32) = .empty;
    defer list.deinit(alloc2);
    try list.append(alloc2, 6);
    _ = @yield();
    try list.append(alloc2, 7);
    return list.items[0] * list.items[1];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL unmanaged-arraylist-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok unmanaged-arraylist-cross: {d}\n", .{got});
}
