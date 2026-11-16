// Expected: error: iterator 'next' requires a mutable receiver
// `&it` is `*const It` here because `it` is a `const` local, so calling
// `next(*Self)` would cast away const.
const It = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

pub fn main() void {
    const it = It{};
    for (&it) |_| {}
}
