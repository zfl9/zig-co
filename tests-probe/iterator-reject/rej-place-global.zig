// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// A global variable is a place with static storage. `*Self` must borrow it,
// exactly like a local; the loop never copies the global into a slot.
const It = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

var global_it = It{};

pub fn main() void {
    for (global_it) |_| {}
}
