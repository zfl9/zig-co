// [R3 graduated] The @task() pointer is stable across a nested z_call chain (multi-level cancel checks) --
// normal completion yields 8; cancel during the suspend -> after resuming it observes canceled and
// returns 0 early.

const std = @import("std");

z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}

z_fn mid(v: u32) u32 {
    // nested z_call: while leaf suspends, mid suspends too
    const r = z_call leaf(v);
    // after resuming: @task() should still point at the root frame (mid's root)
    const t = @task();
    if (t.canceled) return 0;
    return r + 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    // Scenario A: normal completion
    const rt = try @spawn(gpa, mid, .{7});
    while (@resume(rt) != 1) {}
    if (rt.result != 8) std.debug.panic("A want 8, got {d}", .{rt.result});
    // Scenario B: cancel during the suspend -> after mid resumes it checks @task().canceled ->
    // returns 0 early
    const rt2 = try @spawn(gpa, mid, .{7});
    @cancel(rt2);
    while (@resume(rt2) != 1) {}
    if (rt2.result != 0) std.debug.panic("B want 0, got {d}", .{rt2.result});
    std.debug.print("ok: @task in nested z_call\n", .{});
}
