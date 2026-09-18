// T7b-2b: z_call(0)'s argument references a pre0 (segs[0]) def -- the segment immediately before
// the first z_call is pre0,
// cloned only in db0 (label 0, the first-drive chain). When the resume_0 chain (label 1) re-calls
// z_call(0), pre0
// does not run, so the argument travels back as a sub-frame param slot load (= the value stored at
// first drive).
// Numeric trace: g=100 -> pre0: p=101 -> leafC(p) head: g=201 yield ->
// leafC tail: g=301 done (resume_0 re-call passes slot value 101: 201-100=101, correct, but the
// re-call value is unused).
// Expect: link succeeds, RUN=0.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafC(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 100;
}

z_fn comp() void {
    const p = g + 1; // pre0 def
    z_call leafC(p); // the argument points at pre0
    g = g + 1; // tail
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 100;
    const t = try @spawn(gpa.allocator(), comp, .{});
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
