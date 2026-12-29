// Two-level spawn: `leaf` is spawned by `mid` (a root zfn with `Result = error{OutOfMemory}!u32`)
// and also called by `mid` through zcall as a non-root callee. Expect leaf(7) via spawn (70) +
// leaf(4) via zcall (40) + 1 = 111.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = void;
};
zfn leaf(x: u32) error{OutOfMemory}!u32 {
    @yield();
    return x * 10;
}
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-error-set-fs-write.zig).
zfn mid(alloc: std.mem.Allocator) error{OutOfMemory}!u32 {
    const t = try @spawn(alloc, leaf, .{7});
    defer t.free(alloc);
    // wait for the spawned task to finish
    while (t.state == .yielded) @resume(t, {});
    // leaf's second role: zcall callee (non-root; callee R is unrestricted there).
    const direct = try zcall leaf(4);
    return (try t.state.done) + direct + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, mid, .{alloc});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = try task.state.done;
    if (got != 111) {
        std.debug.print("FAIL nested-spawn-two-level: got {d} want 111\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-spawn-two-level: {d}\n", .{got});
}
