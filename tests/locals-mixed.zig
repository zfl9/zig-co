const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Combined: a cross-suspend variable (frame locals) plus two z_call plus z_yield mixed
z_fn leaf_a(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
z_fn leaf_b(v: u32) u32 {
    _ = @yield();
    _ = @yield();
    return v * 2;
}
z_fn parent() u32 {
    var acc: u32 = 100;         // frame locals slot (across a suspend)
    const r1 = z_call leaf_a(10); // the z_call result is bound first (it does not cross)
    acc += r1; // 111 (the acc read is after the z_call, it does not cross a suspend)
    _ = @yield(); // suspend (acc crosses the suspend: a frame slot)
    const r2 = z_call leaf_b(20);
    acc += r2;                  // 151
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    // NOTE: multi-site compositor plus own yield is a mix-reject by design;
    // migrates as-is, the Sema gate is the verdict.
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 151) return error.ValueMismatch;
}
