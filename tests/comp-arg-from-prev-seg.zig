// A zcall argument references a def from the immediately preceding segment (admitted in the
// same window): a value computed inside the mid(0) segment becomes
// the zcall(1) argument. Verification: (1) the setup-chain argument remaps to this chain's
// preceding-segment clone (value = this round's mid result);
// (2) the re-call chain (resume_1) does not re-run mid(0); the argument travels back as a sub-frame
// param slot load (= the value stored at first drive).
// Numeric trace: g=40 -> pre0: pre=41, g=41 -> leafA head g=42 yield ->
// leafA tail g=52 -> mid: m=152 -> leafB(152) head: g=204 yield ->
// leafB tail: g=1204 -> tail: g=1205 done.
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

zfn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}

zfn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}

zfn comp() void {
    const pre = g + 1;
    g = pre;
    zcall leafA();
    const m = g + 100; // mid(0): a def from the immediately preceding segment, used as the zcall(1) argument
    zcall leafB(m);
    g = g + 1; // tail
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    g = 40;
    const t = try @spawn(gpa.allocator(), comp, .{});
    defer settle_and_free(t, gpa.allocator());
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
