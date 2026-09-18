// R1-1f: the precise drive semantics (the correctly understood version) --
// @spawn starts the task and runs it to the first suspend point; @resume continues it.
// (The old u8 signal return is gone; state reads observe the same transitions.)
// A linear task with two yields: spawn consumes yield#1 -> resume#1 suspends at yield#2
// -> resume#2 finishes.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn linear(v: u32) u32 {
    var acc: u32 = v;
    _ = @yield();
    acc += 1;
    _ = @yield();
    acc += 10;
    return acc;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, linear, .{7});
    // @spawn has already run to the first @yield. The first @resume continues:
    // runs acc+=1 -> suspends at the second @yield.
    @resume(rt, .{});
    switch (rt.state) {
        .yielded => {},
        else => return error.R0WantYielded,
    }
    // The second @resume continues: acc+=10 -> return 18 -> done, result ready.
    @resume(rt, .{});
    switch (rt.state) {
        .done => {},
        else => return error.R1WantDone,
    }
    if (rt.state.done != 18) return error.ResultWant18;
}
