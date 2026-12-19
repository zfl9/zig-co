// Nested argument calls split innermost first and evaluate in source order: b finishes before x
// starts, and the outer call starts only after both results are available. The first argument's
// result crosses x's suspension and takes a frame slot; x's result and the outer result stay in
// the shared entry-zone stack slot.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var trace: u32 = 0;
var b_entry: u32 = 0;
var b_exit: u32 = 0;
var x_entry: u32 = 0;
var x_exit: u32 = 0;
var sum_entry: u32 = 0;
var sum_exit: u32 = 0;

zfn b() u32 {
    trace += 1;
    b_entry = trace;
    @yield();
    trace += 1;
    b_exit = trace;
    return 4;
}

zfn x() u32 {
    trace += 1;
    x_entry = trace;
    @yield();
    trace += 1;
    x_exit = trace;
    return 5;
}

zfn sum2(p: u32, q: u32) u32 {
    trace += 1;
    sum_entry = trace;
    @yield();
    trace += 1;
    sum_exit = trace;
    return p + q;
}

zfn worker() u32 {
    return (zcall sum2(zcall b(), zcall x())) +% 1;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != 10) @panic("nested argument result"),
        else => @panic("task did not finish"),
    }
    if (b_entry != 1 or b_exit != 2 or x_entry != 3 or x_exit != 4 or sum_entry != 5 or sum_exit != 6) {
        @panic("nested argument evaluation order");
    }
}
