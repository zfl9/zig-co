const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Multiple z_call points: two different subtasks (children c0/c1 slots)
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
    var a: u32 = z_call leaf_a(10); // crossing later suspends: the result binding must be a frame slot (var)
    _ = &a; // keep var (persist across the suspend); this does not trigger the never-mutated check
    const b = z_call leaf_b(20);
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    if (rt.state.done != 51) return error.ValueMismatch;
}
