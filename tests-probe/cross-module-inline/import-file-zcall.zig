// Same-module control for `root-zcall.zig`: the dependency comes in by path, so `comp` and `leaf`
// belong to one module although they sit in two files. The difference between this arm and the
// `-M` arm is the module boundary and nothing else.
const std = @import("std");
const dep = @import("dep-z.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn comp(v: u32) u32 {
    const a = zcall dep.leaf(v);
    return a + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, comp, .{21});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 43) return error.Want43;
}
