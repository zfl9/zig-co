const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Nested cancel propagation: inside leaf2 @task() returns the *root* frame (the A frame, not leaf2/leaf);
// the z_call result chain in leaf/a checks root.canceled -- on cancel it finishes early (skipping
// the code after the z_call)
z_fn leaf2() u32 {
    _ = @yield();
    const me = @task(); // = the A frame
    std.debug.print("leaf2 task={*} ", .{me});
    return 5;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn leaf() u32 {
    _ = z_call yield_leaf();
    const r = z_call leaf2(); // on cancel: after leaf2 finishes, leaf checks A.canceled -> finishes early
    std.debug.print("leaf-after ", .{}); // no printing on cancel
    return r + 1;
}
z_fn a() u32 {
    const r = z_call leaf(); // on cancel: after leaf finishes, a checks A.canceled -> finishes early
    std.debug.print("a-after ", .{}); // no printing on cancel
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, a, .{});
    // @spawn consumes a's first suspend (leaf's @yield is consumed inside a's first run by the z_call loop)
    // s1: leaf re-runs -> constructs z_call leaf2 -> leaf2's first run suspends at @yield
    // s2: leaf2 finishes its re-run -> leaf's cancel check (canceled) -> a's cancel check
    // (canceled) -> finishes
    // s3: already done
    @cancel(rt, .{});
    // Drive to completion (drive counts differ from the signal era: cancel itself
    // drives; re-driving done is UB).
    while (rt.state == .yielded) @resume(rt, .{});
    switch (rt.state) {
        .done, .canceled => {},
        else => return error.NotConverged,
    }
}
