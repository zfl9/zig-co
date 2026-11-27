const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Probe: the result of @call(.always_inline, pl, .{6}) across a suspend.
// Expect: the normal 42.
fn pl(x: u32) u32 {
    return x * 7;
}
zfn job() u32 {
    const r = @call(.always_inline, pl, .{6});
    @yield();
    return r;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL p13-call-mod-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p13-call-mod-cross: {d}\n", .{got});
}
