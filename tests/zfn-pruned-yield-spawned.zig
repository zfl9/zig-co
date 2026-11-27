const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

// The same pruned declaration, spawned from a body the lowered zfn route claims and then really driven.
// The spawn expansion has to resolve the spawned task's frame type -- the step that used to fail with
// "the child registered no frame type" -- and the task's result travels back through the spawner's
// drive loop, so the task body is observed to have run rather than merely to have been accepted.
const enabled = false;

zfn leaf() u32 {
    if (enabled) {
        @yield();
    }
    return 7;
}

zfn mid(alloc: std.mem.Allocator) u32 {
    const sub = @spawn(alloc, leaf, .{}) catch return 0;
    defer sub.free(alloc);
    // Suspend between the spawn and the drive: the task handle stays live across the suspension.
    @yield();
    while (sub.state == .yielded) @resume(sub, {});
    if (sub.state != .done) return 1;
    return sub.state.done;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, mid, .{alloc});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .done) return error.WantDone;
    if (task.state.done != 7) return error.WantChildResult;
}
