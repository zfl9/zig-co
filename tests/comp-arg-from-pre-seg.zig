// zcall(0)'s argument references a pre0 (segs[0]) def -- the segment immediately before
// the first zcall is pre0,
// cloned only on the first-drive chain (label 0). When the resume_0 chain (label 1) re-calls
// zcall(0), pre0
// does not run, so the argument travels back as a sub-frame param slot load (= the value stored at
// first drive).
// Numeric trace: g=100 -> pre0: p=101 -> leafC(p) head: g=201 yield ->
// leafC tail: g=301 done (resume_0 re-call passes slot value 101: 201-100=101, correct, but the
// re-call value is unused).
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

zfn leafC(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 100;
}

zfn comp() void {
    const p = g + 1; // pre0 def
    zcall leafC(p); // the argument points at pre0
    g = g + 1; // tail
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    g = 100;
    const t = try @spawn(gpa.allocator(), comp, .{});
    defer settle_and_free(t, gpa.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 201) return error.WrongSeg1; // 100+101
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 302) return error.WrongSeg2; // 201+100=301 -> tail +1 = 302
}
