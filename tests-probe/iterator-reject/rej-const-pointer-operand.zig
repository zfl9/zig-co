// Expected: error: iterator 'next' requires a mutable receiver; note: the
// iterator operand points to a const value; use a mutable pointer, or declare
// next as '*const Self'.
// A pointer operand is borrowed, not copied, so `next(*Self)` would have to cast
// away the pointee's constness. The note describes the pointee rather than
// assuming the operand was written as `&it`.
const It = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

fn drive(pointer: *const It) void {
    for (pointer) |_| {}
}

pub fn main() void {
    const it = It{};
    drive(&it);
}
