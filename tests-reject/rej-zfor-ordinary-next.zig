// error: 'zfor' requires next to be declared 'zfn'; use 'for'
// note: a zfor condition emits a zcall
// A `zfor` condition is a zcall site; an ordinary `next` cannot be entered that way.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    at: u32 = 0,

    fn next(self: *Counter) ?u32 {
        if (self.at == 3) return null;
        self.at += 1;
        return self.at;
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
