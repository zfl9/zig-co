// error: is not indexable and not a range
// note: for loop operand must be an indexable value, a range, or an iterator
// note: an iterator declares next as 'fn (Self) ?T', 'fn (*Self) ?T' or 'fn (*const Self) ?T'
// `p` is already `*It`; `&p` is a pointer to the pointer, not an iterator.
const It = struct {
    at: u32 = 0,

    pub fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

fn drive(pointer: *It) void {
    for (&pointer) |_| {}
}

pub fn main() void {
    var it = It{};
    it.at += 0;
    drive(&it);
}
