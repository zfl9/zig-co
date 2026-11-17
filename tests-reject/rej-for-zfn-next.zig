// error: 'for' requires next to be declared 'fn'; use 'zfor'
// note: a for loop emits an ordinary call
// The loop form decides how `next` is called: `for` emits an ordinary call, which a zfn ABI does
// not accept, so the pairing is rejected with the form that does work. The body carries a `zcall`
// of its own because a zfn with no z elements is rejected earlier (an empty compositor).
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

zfn tick() u32 {
    _ = @yield();
    return 0;
}

zfn worker() u32 {
    var it = Counter{};
    var total: u32 = 0;
    for (&it) |value| {
        total += value + zcall tick();
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa.allocator(), worker, .{});
}
