// `continue` re-enters the condition, which for `zfor` means re-entering the same `zcall` site:
// the child frame is reused, the argument is rewritten, and the payload slot is overwritten only
// after the new call delivers. A labeled `continue` from a nested loop does the same to the outer
// site, so the inner site's suspension must not disturb the outer loop's state.
// Coverage: unlabeled `continue` (call count stays N+1), labeled `continue` skipping the rest of
// the inner body, labeled `break` leaving both loops, and `continue` immediately before `break`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_calls: u32 = 0;
var g_inner_calls: u32 = 0;

const Counter = struct {
    end: u32,
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        g_calls += 1;
        @yield();
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

const Inner = struct {
    end: u32,
    at: u32 = 0,

    zfn next(self: *Inner) ?u32 {
        g_inner_calls += 1;
        @yield();
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

// A `continue` abandons the rest of the body and goes back to the condition, so every element is
// still delivered exactly once and the terminating null is still requested.
zfn skipOdds() u32 {
    var it = Counter{ .end = 5 };
    var evens: u32 = 0;
    var skipped: u32 = 0;
    zfor (&it) |value| {
        if (value % 2 != 0) {
            skipped += 1;
            continue;
        }
        evens += value;
    }
    // 5 payload calls and the terminating null.
    if (g_calls != 6) return 0xffff;
    if (skipped != 2) return 0xfffe;
    return evens;
}

// The outer `continue` must reach the outer condition after the inner loop has suspended and
// resumed: the inner site's child frame and payload slot are live across the outer drive.
zfn labeledContinue() u32 {
    var outer = Counter{ .end = 3 };
    var total: u32 = 0;
    outer_loop: zfor (&outer) |a| {
        var inner = Inner{ .end = 3 };
        zfor (&inner) |b| {
            if (a == 1 and b == 1) continue :outer_loop;
            total += a * 10 + b;
        }
    }
    // (0*10+0)+(0*10+1)+(0*10+2) = 3; a=1 b=0 gives 10; a=2 gives 20+21+22 = 63.
    return total;
}

zfn labeledBreak() u32 {
    var outer = Counter{ .end = 4 };
    var seen: u32 = 0;
    outer_loop: zfor (&outer) |a| {
        var inner = Inner{ .end = 4 };
        zfor (&inner) |b| {
            seen += 1;
            if (a == 1 and b == 2) break :outer_loop;
        }
    }
    return seen;
}

// `continue` is not `break`: the loop still ends on the null, and the else branch still runs.
zfn continueThenBreak() u32 {
    var it = Counter{ .end = 3 };
    var runs: u32 = 0;
    var else_ran: u32 = 0;
    zfor (&it) |value| {
        runs += 1;
        if (value == 1) continue;
        if (value == 2) break;
    } else {
        else_ran += 1;
    }
    if (else_ran != 0) return 0xffff;
    return runs;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const odds = try @spawn(alloc, skipOdds, .{});
    while (odds.state == .yielded) @resume(odds, {});
    if (odds.state.done != 2 + 4) return error.WrongSkipOdds;
    odds.free(alloc);

    const continued = try @spawn(alloc, labeledContinue, .{});
    while (continued.state == .yielded) @resume(continued, {});
    if (continued.state.done != 3 + 10 + 63) return error.WrongLabeledContinue;
    continued.free(alloc);

    const broken = try @spawn(alloc, labeledBreak, .{});
    while (broken.state == .yielded) @resume(broken, {});
    // a=0: b=0,1,2,3 (plus the null); a=1: b=0,1,2 then the labeled break.
    if (broken.state.done != 4 + 3) return error.WrongLabeledBreak;
    broken.free(alloc);

    const mixed = try @spawn(alloc, continueThenBreak, .{});
    while (mixed.state == .yielded) @resume(mixed, {});
    // value 0 runs, value 1 continues, value 2 breaks: three body entries.
    if (mixed.state.done != 3) return error.WrongContinueThenBreak;
    mixed.free(alloc);
}
