// Precise drive semantics --
// @spawn starts the task and runs it to the first suspend point; @resume continues it.
// (The old u8 signal return is gone; state reads observe the same transitions.)
// A linear task with two yields: spawn consumes yield#1 -> resume#1 suspends at yield#2
// -> resume#2 finishes.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn linear(v: u32) u32 {
    var acc: u32 = v;
    @yield();
    acc += 1;
    @yield();
    acc += 10;
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, linear, .{7});
    defer settle_and_free(task, alloc);
    // @spawn has already run to the first @yield. The first @resume continues:
    // runs acc+=1 -> suspends at the second @yield.
    @resume(task, {});
    switch (task.state) {
        .yielded => {},
        else => return error.R0WantYielded,
    }
    // The second @resume continues: acc+=10 -> return 18 -> done, result ready.
    @resume(task, {});
    switch (task.state) {
        .done => {},
        else => return error.R1WantDone,
    }
    if (task.state.done != 18) return error.ResultWant18;
}
