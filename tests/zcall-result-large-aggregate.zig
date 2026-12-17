// Large 64-byte aggregate result through the three current call-result paths: caller-result
// delegation (direct return), caller-side .stack/.frame slot copied by a source store, and a
// block value container fed by a call result. Expect: the fields sum to the requested seeds.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const Big = struct {
    a: u64,
    b: u64,
    c: u64,
    d: u64,
    e: u64,
    f: u64,
    g: u64,
    h: u64,
};

pub const ZContext = struct {
    pub const Result = Big;
    pub const ResumeArg = void;
};

zfn leaf(seed: u64) Big {
    @yield();
    return .{
        .a = seed,
        .b = seed + 1,
        .c = seed + 2,
        .d = seed + 3,
        .e = seed + 4,
        .f = seed + 5,
        .g = seed + 6,
        .h = seed + 7,
    };
}

zfn direct_root() Big {
    return @as(Big, zcall leaf(10));
}

zfn store_root() Big {
    var out: Big = .{
        .a = 0,
        .b = 0,
        .c = 0,
        .d = 0,
        .e = 0,
        .f = 0,
        .g = 0,
        .h = 0,
    };
    out = zcall leaf(20);
    return out;
}

zfn container_root(flag: u32) Big {
    const r = blk: {
        if (flag == 0) break :blk zcall leaf(30);
        break :blk zcall leaf(40);
    };
    return r;
}

fn check(value: Big, seed: u64) !void {
    if (value.a != seed or value.b != seed + 1 or value.c != seed + 2 or value.d != seed + 3 or
        value.e != seed + 4 or value.f != seed + 5 or value.g != seed + 6 or value.h != seed + 7)
        return error.BadResult;
}

fn run(alloc: std.mem.Allocator, comptime func: anytype, args: anytype, seed: u64) !void {
    const t = try @spawn(alloc, func, args);
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    try check(t.state.done, seed);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    try run(alloc, direct_root, .{}, 10);
    try run(alloc, store_root, .{}, 20);
    try run(alloc, container_root, .{0}, 30);
    try run(alloc, container_root, .{1}, 40);
}
