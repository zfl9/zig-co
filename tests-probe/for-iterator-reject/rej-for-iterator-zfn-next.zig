// Expected: error: iterator 'next' cannot be a zfn
// `for` emits an ordinary call, and a zfn ABI does not accept one.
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
