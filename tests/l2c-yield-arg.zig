// L2c yield value materialization (ld0 path): @yield() returns the resume arg, used in the
// immediately following chunk.
// Expect: link succeeds, RUN=0; after resume(41) out == 41 and state == .done.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResumeArg = u32;
};

z_fn leaf(out: *u32) void {
    const fd = @yield();
    out.* = fd;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var out: u32 = 0;
    const t = try @spawn(gpa.allocator(), leaf, .{&out});
    @resume(t, 41);
    if (out != 41) return error.BadArg;
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
