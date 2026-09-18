// T3b compositor multi-segment: comp calls z_call leafA / leafB in order, each yielding.
// Observable: after main's first resume A is done and B starts (global g goes 1 -> 2); a second
// resume finishes everything.
// Expect: link succeeds, RUN=0.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafA() void {
    g = 1;
    _ = @yield();
}

z_fn leafB() void {
    g = 2;
    _ = @yield();
}

z_fn comp() void {
    z_call leafA();
    z_call leafB();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.WrongSeg;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {}, // A done, entering B
        else => return error.NotYielded2,
    }
    if (g != 2) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
