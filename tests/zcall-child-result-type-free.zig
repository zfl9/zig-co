// Spec 1.2 puts no ResultType gate on a z_call callee: the same z_fn may serve a caller whose
// result type differs, and only a @spawn target has its return compared against ResultType. The
// station therefore delivers through a slot of the child's own type, which is what the caller
// reads back at each consumer instead of the caller's result location.
// Expect: link succeeds, RUN=0; the caller returns (5 + 7) == 12.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn child(n: u32) u64 {
    _ = @yield();
    return @as(u64, n) * 1000;
}

z_fn parent(a: u32, b: u32) u32 {
    const first: u64 = z_call child(a);
    const second: u64 = z_call child(b);
    return @intCast((first + second) / 1000);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), parent, .{ 5, 7 });
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 12) return error.BadResult;
}
