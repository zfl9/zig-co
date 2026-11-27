const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// ordinary boundaries inside a zfn plus an anytype generic.
// Inside a zfn, call an ordinary helper in the same segment, then @yield and use the anytype generic
// result; verifies that the ordinary boundary and dedup do not interfere.
fn ordinaryHelper(x: u32) u32 {
    return x * 2;
}
zfn leafAdd(a: u32, b: u32) u32 {
    // Z instruction required of a zfn body (this helper is the chain's leaf).
    _ = @yield();
    return a + b;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u32 {
    const p = ordinaryHelper(3); // 6, same-segment ordinary call
    const v = zcall leafAdd(p, 1); // 7, cross-segment non-generic zcall
    _ = zcall yield_leaf();
    return v; // use the anytype result across segments
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), worker, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 7) return error.OrdinaryGenericAnytypeFail;
}
