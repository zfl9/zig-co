const std = @import("std");
// Nested cancel propagation: inside leaf2 @task() returns the *root* frame (the A frame, not leaf2/leaf);
// the z_call result chain in leaf/a checks root.canceled -- on cancel it finishes early (skipping
// the code after the z_call)
z_fn leaf2() u32 {
    @yield();
    const me = @task(); // = the A frame
    std.debug.print("leaf2 task={*} ", .{me});
    return 5;
}
z_fn leaf() u32 {
    @yield();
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
    @cancel(rt);
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    const s3 = @resume(rt);
    std.debug.print("t:{d}{d}{d}\n", .{ s1, s2, s3 });
    if (s2 != 1) @panic("nested cancel should complete by second resume");
    if (s3 != 1) @panic("ldone broken");
}
