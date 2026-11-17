// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// note: if the place is not directly addressable, bind it to a local first
// A value-typed place is not an iterator operand for any receiver. `next(*Self)`
// does not make the storage disappear: the loop never copies it into a slot, so
// the user must spell the borrow.
const It = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

pub fn main() void {
    var it = It{};
    it.at += 0;
    for (it) |_| {}
}
