const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// @yield inside a switch branch
zfn worker(tag: u8) u32 {
    switch (tag) {
        0 => {
            @yield();
            return 100;
        },
        1 => {
            @yield();
            @yield();
            return 200;
        },
        else => return 300,
    }
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    // tag=1 takes two yields; drive exactly to completion (re-driving done is UB).
    const task = try @spawn(alloc, worker, .{1});
    defer settle_and_free(task, alloc);
    @resume(task, {});
    switch (task.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(task, {});
    switch (task.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (task.state.done != 200) return error.ValueMismatch;
}
