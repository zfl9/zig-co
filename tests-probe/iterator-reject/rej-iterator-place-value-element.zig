// Expected: error: for loop operand has a storage location
// note: use 'for (&it)' to borrow the existing storage
// note: if the place is not directly addressable, bind it to a local first
// An element access is a place even when its base is a value expression, so
// `getArray()[0]` is rejected instead of being copied into an iterator slot.
const It = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

fn getArray() [2]It {
    return .{ .{}, .{} };
}

pub fn main() void {
    for (getArray()[0]) |_| {}
}
