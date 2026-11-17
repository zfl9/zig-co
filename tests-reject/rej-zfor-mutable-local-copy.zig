// error: zfor loop over a mutable iterator local would advance a copy
// note: use 'zfor (&it)' to advance the existing local in place
// `next(*Self)` mutates the receiver, so driving a copy would leave the local at its start; the
// borrow is explicit, and the advice names the loop form that was written.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct {
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        _ = @yield();
        if (self.at == 3) return null;
        self.at += 1;
        return self.at;
    }
};

zfn worker() u32 {
    var it = Counter{};
    // Written so the local counts as mutated, which keeps the "never mutated" lint out of the way.
    it.at += 0;
    var total: u32 = 0;
    zfor (it) |value| {
        total += value;
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa.allocator(), worker, .{});
}
