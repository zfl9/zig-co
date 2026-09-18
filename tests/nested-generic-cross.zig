// [graduated V85] The nested generic container ArrayList(ArrayList(u8)) across a suspend (formerly
// tests-bug).
// Main case: append before the yield is fine; the same op after the yield crashed (once SIGSEGV 0x30) --
// stable after the V84 root-cause fix. Expect 42 (6*7).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};

// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
z_fn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var outer: std.ArrayList(std.ArrayList(u8)) = .empty;
    defer outer.deinit(alloc2);
    var inner: std.ArrayList(u8) = .empty;
    defer inner.deinit(alloc2);
    try inner.append(alloc2, 6);
    try outer.append(alloc2, inner);
    _ = @yield();
    try outer.append(alloc2, inner);
    return outer.items[0].items[0] * 7;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL nested-generic-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross: {d}\n", .{got});
}
