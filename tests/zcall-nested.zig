const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 {
    _ = @yield();
    _ = @yield();
    return v * 2;
}
z_fn mid() u32 {
    const a = z_call leaf(21);
    return a + 1;
}
z_fn root() u32 {
    const b = z_call mid();
    return b + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    // Re-driving a done task is UB, so drive exactly to completion.
    while (rt.state == .yielded) @resume(rt, .{});
    // leaf(21)*2=42 -> mid +1=43 -> root +1=44
    if (rt.state.done != 44) return error.Want44;
    std.debug.print("ok {d}\n", .{rt.state.done});
}
