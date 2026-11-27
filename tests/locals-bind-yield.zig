const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf_a(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
zfn leaf_b(v: u32) u32 {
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
    var acc: u32 = 100;
    const r1 = zcall leaf_a(10); // the zcall result is bound first; the acc read moves after the call
    acc += r1;
    _ = zcall yield_leaf();
    const r2 = zcall leaf_b(20);
    acc += r2;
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
    var i: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        i += 1;
        std.debug.print("r{d} ", .{i});
    }
    if (task.state.done != 151) return error.ValueMismatch;
}
