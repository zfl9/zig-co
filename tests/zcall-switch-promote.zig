const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Promoting a z_call inside a switch prong: the prong's z_call result crosses an @yield inside the prong
// (verifies the preventive switch fix for that pitfall -- analyzeProngRuntime saves and restores
// the derived state)
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
z_fn worker(tag: u8) u32 {
    var r: u32 = 0;
    switch (tag) {
        0 => {
            r = z_call leaf(10);
            _ = @yield();
            return r + 1;
        },
        1 => return 99,
        else => return 0,
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{0});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    std.debug.print("t:{d}\n", .{n});
    if (rt.state.done != 21) return error.ValueMismatch;
}
