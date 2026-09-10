const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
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
    _ = @yield();
    // The post-return check in main covers this same value; no second assert needed.
    const result = v;
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 9) return error.WrongResult;
}
