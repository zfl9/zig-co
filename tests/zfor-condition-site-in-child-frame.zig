// A `zfor` condition site inside a *child* frame: this compositor is entered by `zcall`, so the
// site's child frame, argument slot, resume point and cancel guard all live in the caller's frame
// rather than in a root frame, and the loop's suspension is a cascade (`yielded` propagates out of
// two nesting levels). Calling the same compositor twice must give each call its own site state.
// Coverage: a `zfor` loop in a zcall callee; two sequential zcall sites entering the same callee;
// the loop's payload and index surviving the cascade; the caller resuming after each cascade.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_drives: u32 = 0;

const Counter = struct {
    end: u32,
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        g_drives += 1;
        @yield();
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

// This zfn is reached by zcall, so its loop's site is a child-frame site: every suspension has to
// cascade through the caller's site before the root drive returns `.yielded`.
zfn sumChild(end: u32) u32 {
    var it = Counter{ .end = end };
    var total: u32 = 0;
    zfor (&it) |value| {
        total += value;
    }
    return total;
}

zfn sumTwoChildren() u32 {
    // Two call sites into the same callee: each keeps its own child frame and its own loop state.
    const first = zcall sumChild(3);
    const second = zcall sumChild(2);
    return first * 100 + second;
}

zfn sumWithIndexInChild() u32 {
    var it = Counter{ .end = 3 };
    var total: u32 = 0;
    zfor (&it, 10..) |value, index| {
        // The index crossed the cascade as well.
        total += value * 10 + @as(u32, @intCast(index));
    }
    return total;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const two = try @spawn(alloc, sumTwoChildren, .{});
    while (two.state == .yielded) @resume(two, {});
    // (0+1+2) * 100 + (0+1).
    if (two.state.done != 300 + 1) return error.WrongSumTwoChildren;
    two.free(alloc);

    const indexed = try @spawn(alloc, sumWithIndexInChild, .{});
    while (indexed.state == .yielded) @resume(indexed, {});
    // (0*10+10) + (1*10+11) + (2*10+12).
    if (indexed.state.done != 10 + 10 + 11 + 20 + 12) return error.WrongSumWithIndex;
    indexed.free(alloc);
}
