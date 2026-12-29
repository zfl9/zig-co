// A non-void zcall callee result used in the immediately following segment: the result is stored
// in the frame slot and loaded after completion for the tail calculation `v + 100`. Expect 111.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn leafR() u32 {
    g = g + 1;
    @yield();
    g = g + 10;
    return g; // a non-void R leaf is already supported
}

zfn compositor() u32 {
    // non-void callee zfn: the result is used in the immediately following segment (the tail)
    const v = zcall leafR();
    return v + 100;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    g = 0;
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, {});
    switch (t.state) {
        .done => |x| {
            if (x != 111) return error.BadRes; // (1+10)+100
        },
        else => return error.NotDone,
    }
}
