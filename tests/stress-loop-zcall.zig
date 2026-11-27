const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Stress: zcall plus @yield inside a loop -- each round's zcall result gets its call-result slot (r
// crosses the suspend)
// and the acc frame slot is read and written across the suspend; the loop label is re-entered each round.
// Expect result = sum(0..99) = 4950.
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn loop_call(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        const r = zcall leaf(i);
        _ = zcall yield_leaf();
        acc += r;
    }
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, loop_call, .{100});
    defer r.free(alloc);
    var n: usize = 0;
    while (r.state == .yielded) {
        @resume(r, .{});
        n += 1;
        if (n > 500) return error.TooManyResumes;
    }
    if (r.state.done != 4950) return error.ValueMismatch;
    std.debug.print("t:ok\n", .{});
}
