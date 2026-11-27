const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A 64-parameter zfn: the frame's parameter slots reach field index 64, one past the widest
// shift a 64-bit coverage mask could take, so the prologue self-check that proves every slot
// was written has to handle the whole index space (0..63 would have been enough for a mask;
// the pass must not have an argument-count cliff). Both prologues that assert their own coverage
// are pinned: the spawn prologue builds the frame here, and the call-site setup builds a
// child frame of the same shape.
// Expect: 2016 (0..63) from the direct spawn, 2016 more through the call site.
zfn many(
    p0: u32,
    p1: u32,
    p2: u32,
    p3: u32,
    p4: u32,
    p5: u32,
    p6: u32,
    p7: u32,
    p8: u32,
    p9: u32,
    p10: u32,
    p11: u32,
    p12: u32,
    p13: u32,
    p14: u32,
    p15: u32,
    p16: u32,
    p17: u32,
    p18: u32,
    p19: u32,
    p20: u32,
    p21: u32,
    p22: u32,
    p23: u32,
    p24: u32,
    p25: u32,
    p26: u32,
    p27: u32,
    p28: u32,
    p29: u32,
    p30: u32,
    p31: u32,
    p32: u32,
    p33: u32,
    p34: u32,
    p35: u32,
    p36: u32,
    p37: u32,
    p38: u32,
    p39: u32,
    p40: u32,
    p41: u32,
    p42: u32,
    p43: u32,
    p44: u32,
    p45: u32,
    p46: u32,
    p47: u32,
    p48: u32,
    p49: u32,
    p50: u32,
    p51: u32,
    p52: u32,
    p53: u32,
    p54: u32,
    p55: u32,
    p56: u32,
    p57: u32,
    p58: u32,
    p59: u32,
    p60: u32,
    p61: u32,
    p62: u32,
    p63: u32,
) u32 {
    _ = @yield();
    return p0 + p1 + p2 + p3 + p4 + p5 + p6 + p7 +
        p8 + p9 + p10 + p11 + p12 + p13 + p14 + p15 +
        p16 + p17 + p18 + p19 + p20 + p21 + p22 + p23 +
        p24 + p25 + p26 + p27 + p28 + p29 + p30 + p31 +
        p32 + p33 + p34 + p35 + p36 + p37 + p38 + p39 +
        p40 + p41 + p42 + p43 + p44 + p45 + p46 + p47 +
        p48 + p49 + p50 + p51 + p52 + p53 + p54 + p55 +
        p56 + p57 + p58 + p59 + p60 + p61 + p62 + p63;
}
zfn caller() u32 {
    return zcall many(
        0,
        1,
        2,
        3,
        4,
        5,
        6,
        7,
        8,
        9,
        10,
        11,
        12,
        13,
        14,
        15,
        16,
        17,
        18,
        19,
        20,
        21,
        22,
        23,
        24,
        25,
        26,
        27,
        28,
        29,
        30,
        31,
        32,
        33,
        34,
        35,
        36,
        37,
        38,
        39,
        40,
        41,
        42,
        43,
        44,
        45,
        46,
        47,
        48,
        49,
        50,
        51,
        52,
        53,
        54,
        55,
        56,
        57,
        58,
        59,
        60,
        61,
        62,
        63,
    );
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const direct = try @spawn(alloc, many, .{
        0,  1,  2,  3,  4,  5,  6,  7,
        8,  9,  10, 11, 12, 13, 14, 15,
        16, 17, 18, 19, 20, 21, 22, 23,
        24, 25, 26, 27, 28, 29, 30, 31,
        32, 33, 34, 35, 36, 37, 38, 39,
        40, 41, 42, 43, 44, 45, 46, 47,
        48, 49, 50, 51, 52, 53, 54, 55,
        56, 57, 58, 59, 60, 61, 62, 63,
    });
    defer direct.free(alloc);
    while (direct.state == .yielded) @resume(direct, .{});
    const through = try @spawn(alloc, caller, .{});
    defer through.free(alloc);
    while (through.state == .yielded) @resume(through, .{});
    const got: u32 = direct.state.done + through.state.done;
    if (got != 2016 * 2) {
        std.debug.print("FAIL manyarg-64-cross: got {d} want {d}\n", .{ got, 2016 * 2 });
        return error.SnapshotViolation;
    }
    std.debug.print("ok manyarg-64-cross: {d}\n", .{got});
}
