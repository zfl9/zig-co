// error: zfn cannot mix zcall/zfor and @yield
// note: @yield here
// A `zfor` is a compositor element (its condition emits a zcall); a leaf that already suspended
// cannot host one. The loop is reported where it appears, and the note names the earlier `@yield`.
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
    _ = @yield();
    var it = Counter{};
    zfor (&it) |_| {}
}

pub fn main() void {}
