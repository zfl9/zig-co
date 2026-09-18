// L2c minimal resume: void R plus an empty ResumeArg, one yield, should be done after resume.
// Expect: link succeeds, RUN=0; the first call leaves state == .yielded, and after resume state == .done.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResumeArg = struct {};
};

z_fn leaf() void {
    _ = @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
