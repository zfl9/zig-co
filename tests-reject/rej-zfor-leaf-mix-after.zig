// error: zfn cannot mix zcall/zfor and @yield
// The mixture is symmetric: with the `@yield` written after the loop, there is no earlier `@yield`
// to point at, so the declaration-tail check reports it at the function instead.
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

zfn worker() void {
    var it = Counter{};
    zfor (&it) |_| {}
    _ = @yield();
}

pub fn main() void {}
