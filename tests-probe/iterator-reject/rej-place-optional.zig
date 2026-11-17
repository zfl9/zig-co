// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// `it.?` unwraps a place; the result is still a place projection, not a value
// expression. The `*const Self` receiver proves the diagnosis is receiver-free.
const It = struct {
    at: u32 = 0,

    fn next(self: *const @This()) ?u32 {
        if (self.at == 2) return null;
        return self.at;
    }
};

pub fn main() void {
    var maybe: ?It = .{};
    maybe = .{};
    for (maybe.?) |_| {}
}
