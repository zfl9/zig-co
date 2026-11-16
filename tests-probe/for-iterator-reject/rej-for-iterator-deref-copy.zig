// Expected: error: for loop over a dereferenced iterator would advance a copy
// A dereference names storage; copying it loses the advancement. Iterate the
// pointer directly (`for (p)`) or borrow the place (`for (&p.*)`).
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
