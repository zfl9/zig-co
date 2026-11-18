// error: a for loop supports at most one iterator operand
// note: iterator here
// note: iterator here
const It = struct {
    at: u32 = 0,

    pub fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

pub fn main() void {
    for (It{}, It{}) |_, _| {}
}
