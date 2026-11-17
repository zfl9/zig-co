// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// A field access is a place even when the receiver type has a `Self` receiver.
// The explicit borrow is `for (&holder.it)`.
const It = struct {
    at: u32 = 0,

    fn next(self: It) ?u32 {
        if (self.at == 2) return null;
        return self.at;
    }
};

const Holder = struct {
    it: It,
};

pub fn main() void {
    const holder = Holder{ .it = .{} };
    for (holder.it) |_| {}
}
