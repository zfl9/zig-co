// A comptime-foldable array length ([blen(4)]u32) across a suspend:
// zirLenLazy gains the official block_comptime evaluation branch (resolveInlineBody, the same mechanism as
// generic instantiation), so the length is treated like the literal [8]u32; on evaluation failure
// or a non-integer
// value it degrades to the original reject path.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A compile-time-evaluated array length (blen(4)) across a suspend.
// Expect: 42.
fn blen(n: u32) u32 {
    return n * 2;
}
zfn job() u32 {
    var buf: [blen(4)]u32 = [_]u32{0} ** 8;
    buf[3] = 42;
    @yield();
    return buf[3];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL comptime-len-array-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-len-array-cross: {d}\n", .{got});
}
