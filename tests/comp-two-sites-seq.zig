// A multi-segment compositor: comp calls zcall leafA / leafB in order, each yielding.
// Observable: after main's first resume A is done and B starts (global g goes 1 -> 2); a second
// resume finishes everything.
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

zfn leafA() void {
    g = 1;
    _ = @yield();
}

zfn leafB() void {
    g = 2;
    _ = @yield();
}

zfn comp() void {
    zcall leafA();
    zcall leafB();
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t = try @spawn(gpa.allocator(), comp, .{});
    defer settle_and_free(t, gpa.allocator());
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
