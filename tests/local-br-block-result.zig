// A pointer that reaches its storage through a block result is still the local's address. The
// branch delivers the value to the block, and the block's result is what every later consumer
// names, so the analysis can follow it; what decides the placement is only whether a suspension
// stands between the storage and a read of it. `crossing` reads after a yield (the frame is the only
// storage that outlives the access) and `same_run` finishes its reads before the yield (the stack
// home is never observed by a later run).
//
// The flag keeps the block opaque to the optimizer: a block that can deliver one of two addresses is
// still a block whose result slot carries the pointer, which is the value the escape rule used to
// see as leaving the analysis.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn crossing(flag: bool) u32 {
    var x: u32 = 10;
    const p: *u32 = blk: {
        if (flag) break :blk &x;
        break :blk &x;
    };
    p.* += 2;
    _ = @yield();
    p.* += 5;
    return x;
}

zfn same_run(flag: bool) u32 {
    var x: u32 = 20;
    const p: *u32 = blk: {
        if (flag) break :blk &x;
        break :blk &x;
    };
    p.* += 3;
    const got = x;
    _ = @yield();
    return got;
}

fn run(comptime f: anytype, flag: bool) !u32 {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa_state.allocator();
    const t = try @spawn(alloc, f, .{flag});
    while (t.state == .yielded) @resume(t, .{});
    return switch (t.state) {
        .done => |value| value,
        else => @panic("task did not finish"),
    };
}

pub fn main() !void {
    if (try run(crossing, true) != 17) @panic("block-result address across a suspend");
    if (try run(crossing, false) != 17) @panic("block-result address across a suspend");
    if (try run(same_run, true) != 23) @panic("block-result address in one run");
    if (try run(same_run, false) != 23) @panic("block-result address in one run");
}
