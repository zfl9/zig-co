const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// const chain: an arithmetic result based on a promoted value across multiple suspends
// c = a + b is generated in segment 2 (ZIR order) and c is used in segment 3 -- c's AIR value depends on a's
// promoted load, and without re-analysis the load c references is a dead value from segment 1.
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
z_fn worker() u32 {
    const a: u32 = z_call leaf(1); // promotion (a suspend follows)
    const b: u32 = z_call leaf(2); // promotion (a suspend follows)
    const c = a + b; // segment 2 generates the add with inputs from segment 2's reloaded a/b
    const d: u32 = z_call leaf(3); // third suspend: reload a/b/c
    return c + d;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Three suspensions; drive exactly to completion (signals are gone).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 60) return error.ValueMismatch;
}
