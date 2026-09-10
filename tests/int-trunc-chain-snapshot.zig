const std = @import("std");
// @truncate value-transform chain snapshot (V69): an explicit-type const v binds @truncate(big)=9,
// big is then written 0 and a suspend follows -- v must keep the snapshot value 9 from binding time
// (the value enters a promotion slot).
// History: before V69 the trunc chain neither promoted nor blocked it -> segment 1 replay read the
// already-written big=0
// (a silent wrong value) and could even crash during collection; the snapshot is correct after the fix.
z_fn job() u32 {
    var big: u64 = 0x1_0000_0009;
    const v: u32 = @truncate(big);
    big = 0;
    @yield();
    const result = v;
    if (result != 9) @panic("trunc chain snapshot violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 9) @panic("wrong result");
}
