// T3c2 nested compositor pure forwarding: outer z_call inner z_call leaf (no ordinary statements).
// Observable: the leaf yields twice; three main resumes sink and float level by level.
// Expect: link succeeds, RUN=0.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leaf() void {
    g = 1;
    _ = @yield();
    g = 3;
    _ = @yield();
}

z_fn inner() void {
    z_call leaf();
}

z_fn outer() void {
    z_call inner();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), outer, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 3) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
