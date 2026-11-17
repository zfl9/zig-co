// error: iterator 'next' must return an optional type, found 'anyerror!?u32'
// note: zfor cannot propagate errors; use 'while (try it.next())' or declare next as '?E!T'
// Optional outside error union: the loop would have to `try` implicitly, which it does not do.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    at: u32 = 0,

    zfn next(self: *Counter) anyerror!?u32 {
        _ = @yield();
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
