// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// A `const` local is a place just like a `var` local; constness does not turn it
// into a value expression. The receiver here is `*const Self`, proving the
// rejection is about the operand form, not about mutability.
const It = struct {
    at: u32 = 0,

    fn next(self: *const @This()) ?u32 {
        if (self.at == 2) return null;
        return self.at;
    }
};

pub fn main() void {
    const it = It{};
    for (it) |_| {}
}
