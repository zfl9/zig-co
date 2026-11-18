// error: iterator 'next' must return an optional type, found 'u32'
// note: 'for' stops when 'next' returns null
// `for` stops on null, so the return type must be an optional.
const It = struct {
    fn next(self: *@This()) u32 {
        _ = self;
        return 1;
    }
};

pub fn main() void {
    for (It{}) |_| {}
}
