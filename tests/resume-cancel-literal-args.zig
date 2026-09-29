// Expect: link succeeds, RUN=0 (compositor plus literal resume/cancel over the whole chain).
// Path: an anonymous struct literal passed straight to @resume/@cancel (z_resume_arg_ty as rl);
// main spawns comp,
// resume drives comp z_call -> leaf, cancel on the same chain; fd passes through z_call with no
// arguments (comp forwards without arguments).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {
        fd: u32,
    };
};

z_fn leaf() void {
    _ = @yield();
    _ = @yield();
}

z_fn comp() void {
    z_call leaf();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    @resume(t, .{ .fd = 41 });
    // Guard (the drive entry requires state==.yielded): the leaf yields twice -- spawn stops at yield1,
    // the first resume runs seg1 and stops at yield2 (still yielded), the nested @cancel drive is legal,
    // runs seg2 to done plus canceling -> .canceled (the same two-yield structure as l2c-cancel-min).
    @cancel(t, .{ .fd = 0 });
}
