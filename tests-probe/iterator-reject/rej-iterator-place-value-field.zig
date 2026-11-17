// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// note: if the place is not directly addressable, bind it to a local first
// A field is a place even when its base is a value expression. The rule is
// syntactic: AstGen does not trace where `makeHolder()`'s storage came from.
const It = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

const Holder = struct {
    it: It,
};

fn makeHolder() Holder {
    return .{ .it = .{} };
}

pub fn main() void {
    for (makeHolder().it) |_| {}
}
