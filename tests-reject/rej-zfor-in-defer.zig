// error: zfor is not allowed in a defer or errdefer
// A defer body runs on the exits the loop itself might not reach, and the loop's own zcall site
// would in turn need cleanup there; z primitives stay out of defer bodies entirely.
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
    defer {
        zfor (&it) |_| {}
    }
}

pub fn main() void {}
