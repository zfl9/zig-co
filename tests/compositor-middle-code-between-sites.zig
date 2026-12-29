// Ordinary code between two zcall sites (global read/write plus intra-segment def-use): the
// pre-call code runs once on the first drive, each mid-segment runs once after the preceding
// zcall completes, and later segments are not re-run on earlier resumes.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn leafA() void {
    g = g + 1; // A head segment
    @yield();
    g = g + 10; // A tail segment (mid runs only after done)
}

zfn leafB() void {
    g = g + 100; // B head segment
    @yield();
    g = g + 1000; // B tail segment
}

zfn compositor() void {
    const pre = g + 1; // before-first-call: runs once on the first drive
    g = pre; // g becomes 1 (42 if main already set 41)
    zcall leafA();
    // mid(0): runs after leafA is done (g = 1+10+1 = 12? followed in order)
    const m = g + 1; // an intra-segment def (used in this segment only)
    g = m; // 12 -> g = 13
    zcall leafB();
    g = g + 1; // tail: after leafB is done
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    g = 40;
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
    // spawn first drive: before-first-call (40+1=41) -> leafA head (42) -> yield
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 42) return error.WrongSeg1;
    @resume(t, {});
    // resume: leafA tail (52) done -> mid(0) (52+1=53) -> leafB head (153) -> yield
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 153) return error.WrongSeg2;
    @resume(t, {});
    // resume: leafB tail (1153) done -> tail (1154) -> compositor done
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 1154) return error.WrongSeg3;
    // the second resume is already terminal -- no further driving (pairing discipline); stop here.
}
