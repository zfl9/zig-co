// The condition is evaluated for every iteration even when the body captures nothing, and a
// `break` ends the loop without a further `next` call.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_calls: u32 = 0;

const Counter = struct {
    end: u32,
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        g_calls += 1;
        _ = @yield();
        if (self.at == self.end) return null;
        self.at += 1;
        return self.at;
    }
};

zfn discardCapture() u32 {
    var it = Counter{ .end = 3 };
    zfor (&it) |_| {}
    return 0;
}

zfn breakEarly() u32 {
    var it = Counter{ .end = 3 };
    var seen: u32 = 0;
    zfor (&it) |value| {
        seen = value;
        break;
    }
    // One payload call for the first element, and no call after the break.
    if (g_calls != 1) return 0xffff;
    return seen;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const discarded = try @spawn(alloc, discardCapture, .{});
    while (discarded.state == .yielded) @resume(discarded, .{});
    if (discarded.state.done != 0) return error.WrongDiscard;
    if (g_calls != 4) return error.WrongDiscardCalls;

    g_calls = 0;
    const broken = try @spawn(alloc, breakEarly, .{});
    while (broken.state == .yielded) @resume(broken, .{});
    if (broken.state.done != 1) return error.WrongBreak;
    discarded.free(alloc);
    broken.free(alloc);
}
