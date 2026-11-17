// Index companion forms of `zfor`: the unbounded range may come before or after the iterator and
// may start anywhere. It contributes a counter, never a length, so the iterator alone decides
// when the loop stops; the index and the payload both cross the condition site's suspension.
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

zfn fromZero() u32 {
    var it = Counter{ .end = 3 };
    var total: u32 = 0;
    zfor (&it, 0..) |value, index| {
        total += value * 10 + @as(u32, @intCast(index));
    }
    return total;
}

zfn rangeFirst() u32 {
    var it = Counter{ .end = 3 };
    var total: u32 = 0;
    // The capture list follows the input list: the range's counter is written first.
    zfor (0.., &it) |index, value| {
        total += value * 10 + @as(u32, @intCast(index));
    }
    return total;
}

zfn startedRange() u32 {
    var it = Counter{ .end = 3 };
    var total: u32 = 0;
    zfor (&it, 1..) |value, index| {
        total += value * 10 + @as(u32, @intCast(index));
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const zero = try @spawn(alloc, fromZero, .{});
    while (zero.state == .yielded) @resume(zero, .{});
    // (0*10+0) + (1*10+1) + (2*10+2).
    if (zero.state.done != 33) return error.WrongFromZero;
    zero.free(alloc);

    const first = try @spawn(alloc, rangeFirst, .{});
    while (first.state == .yielded) @resume(first, .{});
    if (first.state.done != 33) return error.WrongRangeFirst;
    first.free(alloc);

    const started = try @spawn(alloc, startedRange, .{});
    while (started.state == .yielded) @resume(started, .{});
    // (0*10+1) + (1*10+2) + (2*10+3).
    if (started.state.done != 36) return error.WrongStartedRange;
    started.free(alloc);
}
