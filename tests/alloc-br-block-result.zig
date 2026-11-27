// A pointer that reaches its storage through a block result is still the local's address. The
// branch delivers the value to the block, and the block's result is what every later consumer
// names, so the analysis can follow it; what decides the placement is only whether a suspension
// stands between the storage and a read of it. `crossing` reads after a yield (the frame is the only
// storage that outlives the access), `same_segment` finishes its reads before the yield (the stack
// home is never observed by a later segment), and `loop_carried` writes its read before the yield and
// lets the loop execute it again on the far side of it -- the one shape emission order cannot
// express.
//
// The flag keeps the block opaque to the optimizer: a block that can deliver one of two addresses is
// still a block whose result slot carries the pointer, which is the value the escape rule used to
// see as leaving the analysis.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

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

zfn same_segment(flag: bool) u32 {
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

// The block result is delivered before the suspension and read after it, and the loop brings the
// read back around: emission order writes the read once, the back edge executes it on the far side
// of the yield. Both locals are promoted, because the accumulator is read after the yield and the
// loop counter is read at the head and written by the continue expression on the far side of it.
zfn loop_carried(rounds: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < rounds) : (i += 1) {
        const p: *u32 = blk: {
            break :blk &acc;
        };
        _ = @yield();
        p.* += 1;
    }
    return acc;
}

fn run(comptime f: anytype, flag: bool) !u32 {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const t = try @spawn(alloc, f, .{flag});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    return switch (t.state) {
        .done => |value| value,
        else => @panic("task did not finish"),
    };
}

fn run_rounds(comptime f: anytype, rounds: u32) !u32 {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const t = try @spawn(alloc, f, .{rounds});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    return switch (t.state) {
        .done => |value| value,
        else => @panic("task did not finish"),
    };
}

pub fn main() !void {
    if (try run(crossing, true) != 17) @panic("block-result address across a suspend");
    if (try run(crossing, false) != 17) @panic("block-result address across a suspend");
    if (try run(same_segment, true) != 23) @panic("block-result address in one segment");
    if (try run(same_segment, false) != 23) @panic("block-result address in one segment");
    if (try run_rounds(loop_carried, 2) != 2) @panic("block-result address the loop carries around");
}
