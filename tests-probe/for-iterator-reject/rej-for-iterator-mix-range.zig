// Expected: error: cannot combine an iterator with an indexable or
// bounded-range for operand; use an unbounded index range '0..' instead.
const It = struct {
    at: u32 = 0,

    pub fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

pub fn main() void {
    for (It{}, 0..2) |_, _| {}
}
