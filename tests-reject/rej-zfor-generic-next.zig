// error: iterator 'next' must have a concrete signature
// note: the payload type must be known when the for loop starts
// A generic `next` has no registered user return type yet, so the loop cannot know the payload.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    at: u32 = 0,

    zfn next(self: *Counter, comptime Element: type) ?Element {
        _ = self;
        _ = @yield();
        return null;
    }
};

zfn worker() u32 {
    var it = Counter{};
    var total: u32 = 0;
    zfor (&it) |value| {
        total += value;
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa.allocator(), worker, .{});
}
