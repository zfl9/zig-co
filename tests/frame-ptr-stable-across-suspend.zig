const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// V72 graduated: pointer stability inside the frame across a suspend -- take &v before the suspend
// and store it in a const, then
// write a new value through the pointer after the suspend and read it back through the original
// variable (the same frame-slot address). Idiomatic use: a coroutine callback context handle.
// Note: the pointer must not escape the task (after the task is done the scheduler reclaims the
// frame memory, so an external holder dangles).
zfn job() u32 {
    var v: u32 = 5;
    const p: *u32 = &v;
    @yield();
    p.* = 9;
    return v; // Writing through the in-frame pointer, v reads back 9
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, job, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 9) {
        std.debug.print("FAIL frame-ptr-stable: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok frame-ptr-stable: {d}\n", .{task.state.done});
}
