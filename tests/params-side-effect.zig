const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// zcall argument evaluation timing: the argument expression is evaluated once at the call site
// (segment 0) into the frame params
// and is not re-evaluated after suspend/resume -- the frame slot seq stays 1.
// (Note: a block expression blk with side effects is re-executed by dependency replay across a
// suspend; that is the known
// boundary of an earlier pitfall, so tests avoid it)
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
zfn worker() u32 {
    var seq: u32 = 0;
    seq += 1; // segment 0, does not cross a suspend
    const a = zcall leaf(seq); // argument = 1, evaluated once
    _ = zcall yield_leaf();
    std.debug.print("r{d} ", .{a * 10 + seq}); // a=1, seq=1 -> 11
    return a;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Two suspensions; drive exactly to completion (signals are gone).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 1) return error.ValueMismatch;
}
