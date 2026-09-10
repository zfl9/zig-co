const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Stress: 8 z_call promotion slots plus a dependency chain -- each const result is used across later suspends
// and they form arithmetic dependencies on each other (a later const's add depends on an earlier value).
// Expect result = 1+2+...+8 = 36.
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
z_fn many() u32 {
    const a = z_call leaf(1);
    _ = @yield();
    const b = z_call leaf(2);
    _ = @yield();
    const c = z_call leaf(3);
    _ = @yield();
    const d = z_call leaf(4);
    _ = @yield();
    const e = z_call leaf(5);
    _ = @yield();
    const f = z_call leaf(6);
    _ = @yield();
    const g = z_call leaf(7);
    _ = @yield();
    const h = z_call leaf(8);
    _ = @yield();
    return a + b + c + d + e + f + g + h;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, many, .{});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 36) return error.ValueMismatch;
    std.debug.print("t:ok\n", .{});
}
