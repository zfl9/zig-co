// error: 'next' cannot drive a for loop: expected 'fn (X) ?T', 'fn (*X) ?T' or 'fn (*const X) ?T'
// The receiver has to be the iterator type itself, by value or by one-level pointer.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    at: u32 = 0,

    zfn next(self: u32) ?u32 {
        _ = @yield();
        _ = self;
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
