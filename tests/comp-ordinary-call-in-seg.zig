// Inter-segment ordinary call: comp with two z_calls and segment code containing an ordinary
// function call (with arguments and a return value,
// the result used intra-segment). Verifies the deep copy and remap of the Call extra (an
// independent copy per chain)
// and the remap of an intra-segment call-result def used by later intra-segment instructions.
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

fn ordinaryAdd(a: u32, b: u32) u32 {
    return a + b;
}

fn ordinaryNoop() void {}

zfn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}

zfn leafB() void {
    g = g + 100;
    _ = @yield();
    g = g + 1000;
}

zfn comp() void {
    // pre0: an ordinary call (with arguments, the result used immediately without crossing segments)
    const a = ordinaryAdd(5, 7); // 12
    g = a; // 12
    zcall leafA();
    // mid(0): an ordinary call result used intra-segment (m is used only inside the segment)
    const m = ordinaryAdd(g, 1); // g=22 -> 23
    g = m; // 23
    ordinaryNoop(); // a void call dead value
    const z = ordinaryAdd(m, 100); // 123, z is used only inside this segment
    g = z; // 123
    zcall leafB();
    g = ordinaryAdd(g, 1); // tail segment: the call result used directly
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    defer settle_and_free(t, gpa.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 12 + 1) return error.WrongSeg1; // 12 + leafA head segment 1
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    // leafA tail +10 -> 23; mid: m=24, g=24, z=124, g=124; leafB head +100 -> 224
    if (g != 224) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    // leafB tail +1000 -> 1224; tail: g=1225
    if (g != 1225) return error.WrongSeg3;
}
