// T3c nested compositor with tail code: outer z_call inner(comp) z_call leaf; inner/outer each have
// tail code g=5/6.
// Observable: the leaf yields twice; three main resumes sink and float level by level, with global
// g tracing segment order.
// Expect: link succeeds, RUN=0.
const std = @import("std");

pub const ztask_traits = struct {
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
    g = 5;
}

z_fn outer() void {
    z_call inner();
    g = 6;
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
    if (g != 3) return error.WrongSeg2; // leaf second segment
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, .{});
    if (g != 6) return error.WrongSeg3; // full chain done: leaf done -> inner tail -> outer tail
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
