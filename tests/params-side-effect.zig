const std = @import("std");
// z_call argument evaluation timing: the argument expression is evaluated once at the call site
// (segment 0) into the frame params
// and is not re-evaluated after suspend/resume -- the frame slot seq stays 1.
// (Note: a block expression blk with side effects is re-executed by dependency replay across a
// suspend; that is the known
// boundary of an earlier pitfall, so tests avoid it)
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn worker() u32 {
    var seq: u32 = 0;
    seq += 1; // segment 0, does not cross a suspend
    const a = z_call leaf(seq); // argument = 1, evaluated once
    @yield();
    std.debug.print("r{d} ", .{a * 10 + seq}); // a=1, seq=1 -> 11
    return a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    if (rt.result != 1) @panic("value mismatch");
}
