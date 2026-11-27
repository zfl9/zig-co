const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Combined: a cross-suspend variable (frame locals) plus two zcall plus z_yield mixed
zfn leaf_a(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
zfn leaf_b(v: u32) u32 {
    _ = @yield();
    _ = @yield();
    return v * 2;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn caller() u32 {
    var acc: u32 = 100; // frame locals slot (across a suspend)
    const r1 = zcall leaf_a(10); // the zcall result is bound first (it does not cross)
    acc += r1; // 111 (the acc read is after the zcall, it does not cross a suspend)
    _ = zcall yield_leaf(); // suspend (acc crosses the suspend: a frame slot)
    const r2 = zcall leaf_b(20);
    acc += r2; // 151
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, caller, .{});
    defer task.free(alloc);
    // The bare suspension this case was written with now rides the `yield_leaf` call
    // (mixing the two is banned), so `caller` stays a pure compositor.
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 151) return error.ValueMismatch;
}
