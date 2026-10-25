const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Switch over a tagged union with payload capture, z_call inside the prong and a value read
// across the suspend. The prong that returns an error takes a different road out of the
// dispatch, so the arm's tail is that prong's own terminal. Expect 3*(4+8) = 36.
const Ev = union(enum) { inc: u32, nop };
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 3;
}
z_fn worker(e: Ev) u32 {
    var r: u32 = 0;
    switch (e) {
        .inc => |x| {
            r = z_call leaf(x);
        },
        .nop => {
            r = 7;
        },
    }
    const out = z_call leaf(r);
    return out;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{Ev{ .inc = 4 }});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 36) return error.Want36;
}
