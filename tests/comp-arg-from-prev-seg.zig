// T7b-2: a z_call argument references a def from the immediately preceding segment (admitted in the
// same window): a value computed inside the mid(0) segment becomes
// the z_call(1) argument. Verification: (1) the setup-chain argument remaps to this chain's
// preceding-segment clone (value = this round's mid result);
// (2) the re-call chain (resume_1) does not re-run mid(0); the argument travels back as a sub-frame
// param slot load (= the value stored at first drive).
// Numeric trace: g=40 -> pre0: pre=41, g=41 -> leafA head g=42 yield ->
// leafA tail g=52 -> mid: m=152 -> leafB(152) head: g=204 yield ->
// leafB tail: g=1204 -> tail: g=1205 done.
// Expect: link succeeds, RUN=0.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}

z_fn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}

z_fn comp() void {
    const pre = g + 1;
    g = pre;
    z_call leafA();
    const m = g + 100; // mid(0): a def from the immediately preceding segment, used as the z_call(1) argument
    z_call leafB(m);
    g = g + 1; // tail
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 40;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 42) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 204) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 1205) return error.WrongSeg3;
}
