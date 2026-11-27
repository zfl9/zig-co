// Large struct parameter (18 x u64, memory-copy path) across a suspend --
// sum(1..18)=171.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u64;
    pub const ResumeArg = struct {};
};

const Big = struct {
    a: u64,
    b: u64,
    c: u64,
    d: u64,
    e: u64,
    f: u64,
    g: u64,
    h: u64,
    i: u64,
    j: u64,
    k: u64,
    l: u64,
    m: u64,
    n: u64,
    o: u64,
    p: u64,
    q: u64,
    r: u64,
};

zfn bigsum(v: Big) u64 {
    _ = @yield();
    return v.a + v.b + v.c + v.d + v.e + v.f + v.g + v.h +
        v.i + v.j + v.k + v.l + v.m + v.n + v.o + v.p + v.q + v.r;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const big = Big{
        .a = 1,
        .b = 2,
        .c = 3,
        .d = 4,
        .e = 5,
        .f = 6,
        .g = 7,
        .h = 8,
        .i = 9,
        .j = 10,
        .k = 11,
        .l = 12,
        .m = 13,
        .n = 14,
        .o = 15,
        .p = 16,
        .q = 17,
        .r = 18,
    };
    const task = try @spawn(gpa, bigsum, .{big});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    // sum(1..18) = 171
    if (task.state.done != 171) return error.Want171;
    std.debug.print("ok: big struct param\n", .{});
}
