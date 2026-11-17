// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// `@field(holder, "it")` is the builtin spelling of a field projection, so it is
// classified as a place like `holder.it`. The `Self` receiver does not exempt it.
const It = struct {
    at: u32 = 0,

    fn next(self: It) ?u32 {
        if (self.at == 2) return null;
        return self.at;
    }
};

const Holder = struct {
    it: It,
};

pub fn main() void {
    const holder = Holder{ .it = .{} };
    for (@field(holder, "it")) |_| {}
}
