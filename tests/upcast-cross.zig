// @as upcast multiply-add truncated back across a suspend.
// Mechanism: the mul in `const b: u64 = @as(u64, a) * 2` is registered in the dependency table, and
// during boundary
// replay recomputation zirAsNode's dest_type resolution goes through resolveTypeOrPoison -- the old
// code returned
// poison unconditionally during replay -> analyzeAs got null -> it returned the operand directly
// (the raw u8 value with no zext)
// -> the mul recomputed at u8 width -> a 200*2 overflow panic. The fix: resolve types normally
// during replay; on resolution
// failure zReanalyzeDependents swallows the error and removes the dependency -> consumers hit
// the guard reject and no longer silently take the old value.
// Expect: 402 (200*2+2).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @as upcast (u8->u64) multiply-add then truncate back across a suspend.
// Expect: 402 (200*2+2).

zfn job() u32 {
    const a: u8 = 200;
    const b: u64 = @as(u64, a) * 2;
    _ = @yield();
    return @as(u32, @intCast(b + 2));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 402) {
        std.debug.print("FAIL upcast-cross: got {d} want 402\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok upcast-cross: {d}\n", .{got});
}
