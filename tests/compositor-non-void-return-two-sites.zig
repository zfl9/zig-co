// A compositor returning u32 across two zcall sites: each drive chain tail stores the result, and
// the done payload is 1141 after two yields.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn leafA() void {
    g = g + 1;
    @yield();
    g = g + 10;
}

zfn leafB() void {
    g = g + 100;
    @yield();
    g = g + 1000;
}

zfn compositor() u32 {
    const pre = g + 1; // before-first-call
    g = pre;
    zcall leafA();
    const m = g * 2; // mid(0)
    g = m;
    zcall leafB();
    return g + 7; // tail segment: value = tail-segment def (add)
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    g = 5;
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 7) return error.WrongSeg1; // before-first-call 6 + leafA head 1
    @resume(t, {});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    // leafA tail: 17; mid: m=34, g=34; leafB head: 134
    if (g != 134) return error.WrongSeg2;
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            // leafB tail: 1134; tail segment: g+7=1141
            if (v != 1141) return error.BadRes;
        },
        else => return error.NotDone,
    }
    if (g != 1134) return error.WrongSeg3;
}
