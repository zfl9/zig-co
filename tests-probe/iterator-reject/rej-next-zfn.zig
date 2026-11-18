// error: 'for' requires next to be declared 'fn'; use 'zfor'
// note: a for loop emits an ordinary call
// `for` emits an ordinary call, and a zfn ABI does not accept one; the suspendable loop form is
// `zfor` (see docs/discussions/2026-11-17-zfn-iterator-next.md).
const It = struct {
    zfn next(self: *@This()) ?u32 {
        _ = self;
        _ = @yield();
        return null;
    }
};

pub fn main() void {
    for (It{}) |_| {}
}
