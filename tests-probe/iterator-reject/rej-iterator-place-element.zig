// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// An array element is a place. `Self` still requires the explicit borrow; the
// element's own storage is not copied into the loop.
const It = struct {
    at: u32 = 0,

    fn next(self: It) ?u32 {
        if (self.at == 2) return null;
        return self.at;
    }
};

pub fn main() void {
    const items = [_]It{ .{}, .{} };
    for (items[0]) |_| {}
}
