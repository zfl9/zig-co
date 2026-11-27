// Dogfood: the shape of program this feature exists for, written without the corpus in mind. A
// supervisor owns three workers with different service times, polls them round by round, and at the
// deadline cancels whichever worker has not finished. Each worker runs its service in two steps
// through zcall and adds up what each step completed, so a cancelled worker has to leave the shared
// totals in a state the supervisor can still reason about: only a worker that reached its own end
// counts, and a cancelled one returns early through the cancel path without touching them.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_finished: u32 = 0;
var g_units: u32 = 0;

zfn step(units: u32) u32 {
    var i: u32 = 0;
    while (i < units) : (i += 1) {
        _ = @yield();
    }
    return units;
}

zfn worker(units: u32) u32 {
    var total: u32 = 0;
    var round: u32 = 0;
    while (round < 2) : (round += 1) {
        // The result is consumed in the same round, so this is the shape that does not need to
        // outlive the segment that produced it.
        const done = zcall step(units);
        total += done;
    }
    g_units += total;
    g_finished += 1;
    return total;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    // NOTE: the three handles stay individually named for readability; an array of handles lowers
    // too (tests/task-array-dynamic-index.zig pins the dynamic-index case).
    const fast = try @spawn(alloc, worker, .{2});
    defer fast.free(alloc);
    const steady = try @spawn(alloc, worker, .{5});
    defer steady.free(alloc);
    const slow = try @spawn(alloc, worker, .{7});
    defer slow.free(alloc);

    // The fast worker needs four suspensions plus the drive that returns it, so a deadline of six
    // rounds lets it finish and catches the other two.
    const deadline_round: u32 = 6;
    var fast_settled = false;
    var steady_settled = false;
    var slow_settled = false;
    var round: u32 = 0;
    while (true) {
        round += 1;
        if (round > 32) return error.TooManyRounds;
        if (!fast_settled) {
            if (fast.state == .yielded) @resume(fast, .{});
            fast_settled = fast.state == .done or fast.state == .canceled;
        }
        if (!steady_settled) {
            if (steady.state == .yielded) @resume(steady, .{});
            steady_settled = steady.state == .done or steady.state == .canceled;
        }
        if (!slow_settled) {
            if (slow.state == .yielded) @resume(slow, .{});
            slow_settled = slow.state == .done or slow.state == .canceled;
        }
        if (fast_settled and steady_settled and slow_settled) break;
        if (round == deadline_round) { // deadline: cancel whatever is still suspended
            if (!fast_settled) @cancel(fast, .{});
            if (!steady_settled) @cancel(steady, .{});
            if (!slow_settled) @cancel(slow, .{});
        }
    }
    // Semantics, not timing: a cancelled worker ends in the terminal canceled state and contributes
    // nothing to the totals, while the fast one carries its own result out. How many drives a cancel
    // takes to be honored depends on which suspend point the task sat in when it arrived (observed between
    // one and three extra drives here, and two in the minimal probe), so this pins an upper bound
    // instead of an exact round.
    if (fast.state.done != 4) return error.FastResultWant4;
    if (steady.state != .canceled) return error.SteadyWantCanceled;
    if (slow.state != .canceled) return error.SlowWantCanceled;
    // Two steps of two units each, and nothing from the cancelled workers.
    if (g_finished != 1) return error.FinishedWant1;
    if (g_units != 4) return error.UnitsWant4;
    if (round > deadline_round + 3) return error.CancelLatencyTooLong;
}
