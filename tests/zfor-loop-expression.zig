// A `zfor` is an expression like any other loop: `break value` carries a value out of it, and
// `else value` supplies the value for natural exhaustion. The condition site's suspension is on
// both paths, so the value has to survive the last `next` call before the loop decides.
// Coverage: `break value` from inside the body, `else` value on exhaustion (including an iterator
// that yields nothing), both forms in one zfn, and the index companion alongside a loop value.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Counter = struct {
    end: u32,
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        @yield();
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

// `break value` leaves the loop with the payload-derived value; the `else` branch is the value
// taken when the condition returns null before the break was reached.
zfn breakValue() u32 {
    var it = Counter{ .end = 5 };
    const found = zfor (&it) |value| {
        if (value == 3) break value * 10;
    } else 99;
    return found;
}

// An iterator that yields nothing still runs the condition once and takes the `else` value.
zfn elseValue() u32 {
    var it = Counter{ .end = 0 };
    const exhausted = zfor (&it) |_| {} else 7;
    return exhausted;
}

// The same shapes computed in one zfn: two loop expressions, each with its own site, its own
// payload slot and its own value.
zfn twoExpressions() u32 {
    var outer = Counter{ .end = 4 };
    var sum: u32 = 0;
    const stopped = zfor (&outer) |value| {
        sum += value;
        if (value == 1) break value;
    } else 0xffff;

    var inner = Counter{ .end = 2 };
    const counted = zfor (&inner, 0..) |value, index| {
        sum += value;
        if (index == 1) break sum;
    } else 0xfffe;

    return stopped * 10000 + counted;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const broke = try @spawn(alloc, breakValue, .{});
    while (broke.state == .yielded) @resume(broke, {});
    if (broke.state.done != 30) return error.WrongBreakValue;
    broke.free(alloc);

    const exhausted = try @spawn(alloc, elseValue, .{});
    while (exhausted.state == .yielded) @resume(exhausted, {});
    if (exhausted.state.done != 7) return error.WrongElseValue;
    exhausted.free(alloc);

    const both = try @spawn(alloc, twoExpressions, .{});
    while (both.state == .yielded) @resume(both, {});
    // First site: 0 + 1 = 1, break carries 1. Second site: sum 1 + 0 = 1, then 1 + 1 = 2, break
    // carries 2. 1 * 10000 + 2.
    if (both.state.done != 10002) return error.WrongTwoExpressions;
    both.free(alloc);
}
