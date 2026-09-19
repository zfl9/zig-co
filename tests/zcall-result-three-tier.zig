// The three tiers a station result can reach its consumer by, in one program. `direct_return` hands
// its result straight to its own return, which is the single delivery shape the emitter can pass
// through, so no slot is involved at all; `two_reads` reads the result twice inside the run that
// produces it, so the slot it is delivered through does not have to survive a suspension;
// `crossing` reads its first result only after a second station has run, which only the frame can
// carry, while that second result is read in its own run; and the children suspend three times
// before they return, which is the case the stack tier's lifetime argument has to get right (a child
// takes the delivery pointer from the result argument of each call, so a resume hands it the slot
// this drive allocated).
const std = @import("std");

pub const ztask_traits = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn multi_yield(v: u32) u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        _ = @yield();
    }
    return v * 10;
}

z_fn two_reads(v: u32) u32 {
    const r = z_call multi_yield(v);
    return r + r;
}

z_fn direct_return(v: u32) u32 {
    return z_call multi_yield(v);
}

z_fn crossing(v: u32) u32 {
    const r = z_call multi_yield(v);
    const t = z_call multi_yield(1);
    return r + t;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const same_run = try @spawn(alloc, two_reads, .{3});
    while (same_run.state == .yielded) @resume(same_run, .{});
    if (same_run.state.done != 60) return error.SameRunWant60;
    const passed = try @spawn(alloc, direct_return, .{3});
    while (passed.state == .yielded) @resume(passed, .{});
    if (passed.state.done != 30) return error.DirectWant30;
    const across = try @spawn(alloc, crossing, .{3});
    while (across.state == .yielded) @resume(across, .{});
    if (across.state.done != 40) return error.CrossingWant40;
}
