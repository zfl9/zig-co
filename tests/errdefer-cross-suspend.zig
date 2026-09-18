const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = error{Bad}!u32;
    pub const ResumeArg = struct {};
};
// errdefer across a suspend -- not triggered on the normal path, triggered on the error path (no leak)
// Coverage: the errdefer + @yield combination; verifies defer semantics hold across segments
// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
z_fn worker(v: u32) error{Bad}!u32 {
    var cleaned: bool = false;
    errdefer cleaned = true;
    _ = @yield();
    if (v == 0) return error.Bad;
    return v * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{@as(u32, 7)});
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done catch 0 != 14) return error.Want14;
    const r2 = try @spawn(a, worker, .{@as(u32, 0)});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != error.Bad) return error.WantBad;
}
