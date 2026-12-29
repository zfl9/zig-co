const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Probe: @setRuntimeSafety(false) inside a zfn plus an ordinary snapshot read across segments.
// Expect: the normal 55.
zfn job() u32 {
    @setRuntimeSafety(false);
    const x: u32 = 5;
    const v = x;
    @yield();
    return v * 10 + x;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 55) {
        std.debug.print("FAIL set-runtime-safety-cross: got {d} want 55\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok set-runtime-safety-cross: {d}\n", .{got});
}
