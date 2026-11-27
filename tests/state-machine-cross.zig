const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A bool parameter plus a two-suspend state machine: writes between segments and branch use of the parameter.
// Expect: 42 ((1+1)*21).
zfn job(mode: bool) u32 {
    var n: u32 = 1;
    @yield();
    n += 1;
    @yield();
    if (mode) n *= 21;
    return n;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{true});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL state-machine-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok state-machine-cross: {d}\n", .{got});
}
