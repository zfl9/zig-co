// Two zfor sites nested in one zfn: each keeps its own child frame, payload slot and iterator
// state, so an inner suspension cannot disturb the outer loop's condition.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    end: u32,
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        _ = @yield();
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

zfn crossed() u32 {
    var outer = Counter{ .end = 2 };
    var total: u32 = 0;
    zfor (&outer) |a| {
        var inner = Counter{ .end = 3 };
        zfor (&inner) |b| {
            total += a * 10 + b;
        }
    }
    return total;
}

// The same two sites one after the other: the second loop starts from its own state.
zfn sequential() u32 {
    var it = Counter{ .end = 4 };
    var first: u32 = 0;
    zfor (&it) |value| {
        first += value;
        break;
    }
    var second: u32 = 0;
    zfor (&it) |value| {
        second += value;
    }
    return first * 100 + second;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    // (0+1+2) + (10+11+12) = 36.
    const nested = try @spawn(alloc, crossed, .{});
    while (nested.state == .yielded) @resume(nested, .{});
    if (nested.state.done != 36) return error.WrongNested;
    nested.free(alloc);

    // First loop takes element 0; the second continues 1 + 2 + 3 = 6.
    const after_break = try @spawn(alloc, sequential, .{});
    while (after_break.state == .yielded) @resume(after_break, .{});
    if (after_break.state.done != 6) return error.WrongSequential;
    after_break.free(alloc);
}
