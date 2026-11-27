// T7a inter-segment code: comp with two z_calls and ordinary code between them (data inlined:
// global read/write plus intra-segment def-use).
// Mid-segment semantics: runs once after zcall(i) is done; repeated yields do not re-run it; a
// resume restores from the suspended zcall and
// runs the rest of the chain (including later mid). pre0 (the code before the first zcall) runs
// only on the first drive.
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

zfn leafA() void {
    g = g + 1; // A head segment
    _ = @yield();
    g = g + 10; // A tail segment (mid runs only after done)
}

zfn leafB() void {
    g = g + 100; // B head segment
    _ = @yield();
    g = g + 1000; // B tail segment
}

zfn comp() void {
    const pre = g + 1; // pre0: runs once on the first drive
    g = pre; // g becomes 1 (42 if main already set 41)
    zcall leafA();
    // mid(0): runs after leafA is done (g = 1+10+1 = 12? followed in order)
    const m = g + 1; // an intra-segment def (used in this segment only)
    g = m; // 12 -> g = 13
    zcall leafB();
    g = g + 1; // tail: after leafB is done
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    g = 40;
    const t = try @spawn(gpa.allocator(), comp, .{});
    defer settle_and_free(t, gpa.allocator());
    // spawn first drive: pre0 (40+1=41) -> leafA head (42) -> yield
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 42) return error.WrongSeg1;
    @resume(t, .{});
    // resume: leafA tail (52) done -> mid(0) (52+1=53) -> leafB head (153) -> yield
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 153) return error.WrongSeg2;
    @resume(t, .{});
    // resume: leafB tail (1153) done -> tail (1154) -> comp done
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 1154) return error.WrongSeg3;
    // the second resume is already terminal -- no further driving (pairing discipline); stop here.
}
