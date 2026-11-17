// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// A function parameter is a local value binding, not a value expression. The
// `Self` receiver rejects it exactly like `*Self` and `*const Self`.
const It = struct {
    at: u32 = 0,

    fn next(self: It) ?u32 {
        if (self.at == 2) return null;
        return self.at;
    }
};

fn drive(it: It) void {
    for (it) |_| {}
}

pub fn main() void {
    drive(.{});
}
