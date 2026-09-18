const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A generic z_fn returning the generic T -- poison at declaration time, re-evaluated in synth_block
// at instantiation time
// Coverage: a single @spawn instantiation of z_fn gen(comptime T, v:T) T (it crashed with
// generic_poison before the fix)
z_fn gen(comptime T: type, v: T) T {
    _ = @yield();
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa_alloc = gpa.allocator();
    const r1 = try @spawn(gpa_alloc, gen, .{ u32, @as(u32, 42) });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 42) return error.Bad;
}
