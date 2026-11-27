const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// @fieldParentPtr recovers the outer struct pointer from a member pointer, then derefs across a suspend.
// Expect: 43 (1*40+3).
const Outer = struct { tag: u32, inner: Inner };
const Inner = struct { x: u32, y: u32 };
zfn job() u32 {
    var o: Outer = .{ .tag = 1, .inner = .{ .x = 5, .y = 3 } };
    const p: *Inner = &o.inner;
    const back: *Outer = @fieldParentPtr("inner", p);
    @yield();
    return back.tag * 40 + back.inner.y;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 43) {
        std.debug.print("FAIL field-parent-ptr-cross: got {d} want 43\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok field-parent-ptr-cross: {d}\n", .{got});
}
