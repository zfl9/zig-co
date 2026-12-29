// A multi-segment compositor calling two zcall leaves in order: the first resume completes A and
// starts B (g goes 1 -> 2); the second resume finishes everything.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn leafA() void {
    g = 1;
    @yield();
}

zfn leafB() void {
    g = 2;
    @yield();
}

zfn compositor() void {
    zcall leafA();
    zcall leafB();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.WrongSeg;
    @resume(t, {});
    switch (t.state) {
        .yielded => {}, // A done, entering B
        else => return error.NotYielded2,
    }
    if (g != 2) return error.WrongSeg2;
    @resume(t, {});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
