// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// A capture is a named local binding; the operand form is `place` regardless of
// how the captured value was produced. The `*Self` receiver does not change that.
const It = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

pub fn main() void {
    var maybe: ?It = .{};
    maybe = .{};
    if (maybe) |it| {
        for (it) |_| {}
    }
}
