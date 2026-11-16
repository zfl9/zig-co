// Expected: error: iterator 'next' must return an optional type, found the
// elaborated inferred error set followed by '!?u32' (the declaration spells it
// '!?u32'); and note: for cannot propagate errors; use 'while (try it.next())'
// or declare next as '?E!T'.
// An error union on the outside has no propagation channel inside `for`.
const It = struct {
    fn next(self: *@This()) !?u32 {
        _ = self;
        return null;
    }
};

pub fn main() void {
    for (It{}) |_| {}
}
