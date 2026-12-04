// error: cannot capture a reference to an iterator element
// note: capture the value; if 'next' returns '?*T', the value is already a pointer
// An iterator yields values, not stable element storage. If `next` returns
// `?*T`, a plain `|x|` capture already provides the pointer.
const It = struct {
    at: u32 = 0,

    pub fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

pub fn main() void {
    for (It{}) |*element| {
        _ = element;
    }
}
