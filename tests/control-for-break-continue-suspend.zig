const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// for + break/continue with a suspend -- loop control flow across segments
z_fn worker(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        _ = @yield();
        if (i == 2) continue;
        if (i == 5) break;
        sum += i;
    }
    return sum;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r = try @spawn(a, worker, .{@as(u32, 10)});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 8) return error.Want8;
}
