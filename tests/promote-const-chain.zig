const std = @import("std");
// const chain: an arithmetic result based on a promoted value across multiple suspends
// c = a + b is generated in segment 2 (ZIR order) and c is used in segment 3 -- c's AIR value depends on a's
// promoted load, and without re-analysis the load c references is a dead value from segment 1.
z_fn leaf(v: u32) u32 {
    @yield();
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
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    const s3 = @resume(rt);
    const s4 = @resume(rt);
    std.debug.print("t:{d}{d}{d}{d}\n", .{ s1, s2, s3, s4 });
    if (rt.result != 60) @panic("value mismatch");
}
