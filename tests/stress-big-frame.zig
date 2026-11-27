const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Stress: a large frame -- 30 explicit-type locals interleaved with @yield, all surviving across
// suspends in frame slots.
// Expect result = sum(2..31) = 495 (every var is force-mutated by +1).
zfn big_frame() u32 {
    var l0: u32 = 1;
    var l1: u32 = 2;
    var l2: u32 = 3;
    var l3: u32 = 4;
    var l4: u32 = 5;
    var l5: u32 = 6;
    var l6: u32 = 7;
    var l7: u32 = 8;
    var l8: u32 = 9;
    var l9: u32 = 10;
    _ = @yield();
    // Force all vars to be mutable (otherwise Zig reports "consider using const");
    // the values become 2..31
    l0 += 1;
    l1 += 1;
    l2 += 1;
    l3 += 1;
    l4 += 1;
    l5 += 1;
    l6 += 1;
    l7 += 1;
    l8 += 1;
    l9 += 1;
    var l10: u32 = 11;
    var l11: u32 = 12;
    var l12: u32 = 13;
    var l13: u32 = 14;
    var l14: u32 = 15;
    var l15: u32 = 16;
    var l16: u32 = 17;
    var l17: u32 = 18;
    var l18: u32 = 19;
    var l19: u32 = 20;
    _ = @yield();
    l10 += 1;
    l11 += 1;
    l12 += 1;
    l13 += 1;
    l14 += 1;
    l15 += 1;
    l16 += 1;
    l17 += 1;
    l18 += 1;
    l19 += 1;
    var l20: u32 = 21;
    var l21: u32 = 22;
    var l22: u32 = 23;
    var l23: u32 = 24;
    var l24: u32 = 25;
    var l25: u32 = 26;
    var l26: u32 = 27;
    var l27: u32 = 28;
    var l28: u32 = 29;
    var l29: u32 = 30;
    _ = @yield();
    l20 += 1;
    l21 += 1;
    l22 += 1;
    l23 += 1;
    l24 += 1;
    l25 += 1;
    l26 += 1;
    l27 += 1;
    l28 += 1;
    l29 += 1;
    return l0 + l1 + l2 + l3 + l4 + l5 + l6 + l7 + l8 + l9 +
        l10 + l11 + l12 + l13 + l14 + l15 + l16 + l17 + l18 + l19 +
        l20 + l21 + l22 + l23 + l24 + l25 + l26 + l27 + l28 + l29;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, big_frame, .{});
    defer r.free(alloc);
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 495) return error.ValueMismatch;
    std.debug.print("t:ok\n", .{});
}
