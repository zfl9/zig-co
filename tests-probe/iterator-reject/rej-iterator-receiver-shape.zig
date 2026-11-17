// Expected: error: 'next' cannot drive a for loop: expected 'fn (X) ?T',
// 'fn (*X) ?T' or 'fn (*const X) ?T'
// The receiver must be `Self`, `*Self`, or `*const Self`; `**Self` is not one.
const It = struct {
    fn next(self: **@This()) ?u32 {
        _ = self;
        return null;
    }
};

pub fn main() void {
    for (It{}) |_| {}
}
