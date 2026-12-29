const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A nested field snapshot across a suspend: `const v = s.inner.x` keeps 5 while `s.inner.x` is
// rewritten to 9 before the yield. Result: 5 * 1000 + 9 = 5009.
const Inner = struct { x: u32, y: u32 };
const Outer = struct { inner: Inner, tag: u32 };

zfn job() u32 {
    var s = Outer{ .inner = .{ .x = 5, .y = 3 }, .tag = 1 };
    const v = s.inner.x;
    s.inner.x = 9;
    @yield();
    return v * 1000 + s.inner.x;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const expected: u32 = 5009;
    if (task.state.done != expected) {
        std.debug.print("FAIL nested-struct-field-snapshot: got {d} want 5009\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-struct-field-snapshot: {d}\n", .{task.state.done});
}
