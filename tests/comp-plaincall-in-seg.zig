// T7b inter-segment ordinary call: comp with two z_calls and segment code containing an ordinary
// function call (with arguments and a return value,
// the result used intra-segment). Verifies the deep copy and remap of the Call extra (an
// independent copy per chain)
// and the remap of an intra-segment call-result def used by later intra-segment instructions.
// Expect: link succeeds, RUN=0.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

fn plainAdd(a: u32, b: u32) u32 {
    return a + b;
}

fn plainNoop() void {}

z_fn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}

z_fn leafB() void {
    g = g + 100;
    _ = @yield();
    g = g + 1000;
}

z_fn comp() void {
    // pre0: an ordinary call (with arguments, the result used immediately without crossing segments)
    const a = plainAdd(5, 7); // 12
    g = a; // 12
    z_call leafA();
    // mid(0): an ordinary call result used intra-segment (m is used only inside the segment)
    const m = plainAdd(g, 1); // g=22 -> 23
    g = m; // 23
    plainNoop(); // a void call dead value
    const z = plainAdd(m, 100); // 123, z is used only inside this segment
    g = z; // 123
    z_call leafB();
    g = plainAdd(g, 1); // tail segment: the call result used directly
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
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
