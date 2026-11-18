// error: cannot combine an iterator with an indexable or bounded-range for operand
// note: iterator here
// note: indexable operand here
// note: the iterator has no length, so the equal-length rule cannot be checked
// note: use an unbounded index range '0..' if an index is needed
// The input notes name the two operands that conflict.
const It = struct {
    at: u32 = 0,

    pub fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

pub fn main() void {
    for (It{}, [_]u32{ 1, 2 }) |_, _| {}
}
