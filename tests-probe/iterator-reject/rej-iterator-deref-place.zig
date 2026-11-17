// Expected: error: for loop operand has a storage location
// note: use the pointer directly, or 'for (&p.*)'
// A dereference names existing storage. Passing the pointer itself borrows that
// storage; `&p.*` spells the same borrow as a place.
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
    const pointer = &it;
    for (pointer.*) |_| {}
}
