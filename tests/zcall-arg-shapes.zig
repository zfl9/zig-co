// A z_call argument is an ordinary expression: the comment in net-timeout-cancel claimed it had to
// be a simple one, which the pass does not bear out. A binary expression, a nested plain call and a
// pre-bound local all go through, and the result is the sum of what each leaf returned.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}

fn double(v: u32) u32 {
    return v * 2;
}

z_fn caller(seed: u32) u32 {
    const a = z_call leaf(seed + 1);
    const b = z_call leaf(double(seed));
    const bound: u32 = seed * 3;
    const c = z_call leaf(bound);
    return a + b + c;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, caller, .{2});
    while (t.state == .yielded) @resume(t, .{});
    // 3 + 4 + 6
    if (t.state.done != 13) return error.ResultWant13;
}
