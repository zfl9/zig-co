// L2c yield value materialization (frame path): the first yield value is used after one more yield,
// and the intermediate resume rewrites the resuming payload, so the value must survive through a frame slot.
// Expect: link succeeds, RUN=0; after two resumes out == 41 (not the second resume's 7) and done.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResumeArg = u32;
};

z_fn leaf(out: *u32) void {
    const a = @yield();
    _ = @yield();
    out.* = a;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var out: u32 = 0;
    const t = try @spawn(gpa.allocator(), leaf, .{&out});
    @resume(t, 41);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 7);
    if (out != 41) return error.BadArg;
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
