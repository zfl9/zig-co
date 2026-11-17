// error: zfor is not allowed in a comptime block
// A suspendable loop has no comptime form to fold to: suspension is a runtime event.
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
    comptime {
        var it = Counter{};
        zfor (&it) |_| {}
    }
}

pub fn main() void {}
