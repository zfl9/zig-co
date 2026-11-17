// error: inline zfor is not supported
// note: zfor is a suspendable loop; it is not unrolled
// `inline for` unrolls at comptime; a loop whose condition is a zcall has no such form.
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
    inline zfor (&it) |_| {}
}

pub fn main() void {}
