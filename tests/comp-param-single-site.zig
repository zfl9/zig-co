// A compositor with a user parameter: comp(x) -> zcall leaf(x); the leaf parameter writes a
// global to verify the chain is complete.
// Observable: after done the global g == 42 (the parameter chain comp frame -> leaf frame is complete).
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

zfn leaf(a: u32) void {
    g = a + 1;
    _ = @yield();
    g = a + 2;
}

zfn comp(x: u32) void {
    zcall leaf(x);
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t = try @spawn(gpa.allocator(), comp, .{@as(u32, 41)});
    defer settle_and_free(t, gpa.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 42) return error.ParamLost;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 43) return error.ParamLost2;
}
