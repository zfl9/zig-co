// Expected: error: for loop over a mutable iterator local would advance a copy
// `next(*Self)` advances the iterator object itself, so iterating a `var` local
// by value would advance a copy; the local would still sit at its start.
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
