const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Probe: @field(s, "x") dynamic field snapshot read across a suspend.
// Expect: the normal 6.
const S = struct { x: u32, y: u32 };
zfn job() u32 {
    const s: S = .{ .x = 5, .y = 3 };
    const v = @field(s, "x");
    @yield();
    return v + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL p07-dynamic-field-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p07-dynamic-field-cross: {d}\n", .{got});
}
