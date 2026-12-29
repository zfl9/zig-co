// A zcall argument references a value computed in the segment between two zcalls; on the resumed
// re-call the earlier segment does not re-run, so the argument travels through the child frame's
// parameter slot. Expect done payload 1205.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn leafA() void {
    g = g + 1;
    @yield();
    g = g + 10;
}

zfn leafB(v: u32) void {
    g = g + v;
    @yield();
    g = g + 1000;
}

zfn compositor() void {
    const pre = g + 1;
    g = pre;
    zcall leafA();
    const m = g + 100; // mid(0): a def from the immediately preceding segment, used as the zcall(1) argument
    zcall leafB(m);
    g = g + 1; // tail
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    g = 40;
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 42) return error.WrongSeg1;
    @resume(t, {});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 204) return error.WrongSeg2;
    @resume(t, {});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 1205) return error.WrongSeg3;
}
