// The nested generic container ArrayList(ArrayList(u8)) across a suspend.
// Main case: append before the yield is fine; the same op after the yield crashed (once SIGSEGV 0x30).
// Expect 42 (6*7).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};

// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-errset-fs-write.zig).
zfn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = try task.state.done;
    if (got != 42) {
        std.debug.print("FAIL nested-generic-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross: {d}\n", .{got});
}
