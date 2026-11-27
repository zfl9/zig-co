// comp non-void R (two z_calls): comp returns u32; done payload after two yields recover.
// Verifies that non-void R coexists with a multi-segment chain: every drive/resume chain tail
// stores the result.
// Numeric: g=5 -> pre0: g=6 -> leafA head: g=7 yield -> leafA tail: g=17 -> mid: m=34,
// g=34 -> leafB head: g=134 yield -> leafB tail: g=1134 -> tail segment return g+7=1141.
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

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

zfn comp() u32 {
    const pre = g + 1; // pre0
    g = pre;
    zcall leafA();
    const m = g * 2; // mid(0)
    g = m;
    zcall leafB();
    return g + 7; // tail segment: value = tail-segment def (add)
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    g = 5;
    const t = try @spawn(gpa.allocator(), comp, .{});
    defer settle_and_free(t, gpa.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 7) return error.WrongSeg1; // pre0 6 + leafA head 1
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    // leafA tail: 17; mid: m=34, g=34; leafB head: 134
    if (g != 134) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            // leafB tail: 1134; tail segment: g+7=1141
            if (v != 1141) return error.BadRes;
        },
        else => return error.NotDone,
    }
    if (g != 1134) return error.WrongSeg3;
}
