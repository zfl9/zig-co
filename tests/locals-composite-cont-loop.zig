const std = @import("std");
// cont-suffix loop plus composite locals plus a suspend after the loop (B3/bug#3 shape two):
// it once crashed twice -- (1) a block with an escaping break was registered for replay -> zirBreak
// null; (2) the reload table
// entry slot_idx of a frame-slot load inside the loop head was reset to 0 by branch scope
// restoration (zRestoreLocalScope dropped
// slot_idx) -> the boundary reload read from l0 (arr) -> a "[4]u32 vs comptime_int" type drift.
// Fix: the zBlockHasEscapingBreak exemption plus carrying slot_idx throughout snapshot and restore
z_fn worker() u32 {
    var arr: [4]u32 = .{ 0, 0, 0, 0 };
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        arr[0] += 1;
    }
    @yield();
    return arr[0] * 10 + i;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = @resume(rt);
    const sig = @resume(rt);
    if (sig != 1) @panic("not done");
    if (rt.result != 33) @panic("value mismatch");
}
