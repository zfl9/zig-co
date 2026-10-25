// plant minimal loop-body direct suspend: a suspend directly inside the while body, with a var
// counter across iterations (memory naturally survives).
// Expect: PASS, RUN=0 (n=3 -> 3 resumes -> done(300), g=3).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};
var g: u32 = 0;

z_fn leaf(n: u32) u32 {
    var i: u32 = 0;
    while (i < n) {
        _ = @yield();
        i += 1;
    }
    g = i;
    return i * 100;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{3});
    // A block-level @resume inside main does not expand (the expandDrive top-level scan
    // limitation); three explicit calls here.
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 300) return error.BadVal;
        },
        else => return error.NotDone,
    }
    if (g != 3) return error.BadG;
}
