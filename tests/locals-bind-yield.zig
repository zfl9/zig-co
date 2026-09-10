const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf_a(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
z_fn leaf_b(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
z_fn parent() u32 {
    var acc: u32 = 100;
    const r1 = z_call leaf_a(10); // the z_call result is bound first; the acc read moves after the call
    acc += r1;
    _ = @yield();
    const r2 = z_call leaf_b(20);
    acc += r2;
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    // NOTE: multi-site compositor plus own yield is a mix-reject by design;
    // migrates as-is, the Sema gate is the verdict.
    var i: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        i += 1;
        std.debug.print("r{d} ", .{i});
    }
    if (rt.state.done != 151) return error.ValueMismatch;
}
