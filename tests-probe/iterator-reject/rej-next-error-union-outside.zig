// error: iterator 'next' must return an optional type, found
// note: for cannot propagate errors; use 'while (try it.next())' or declare next as '?E!T'
// The declaration spells the payload '!?u32'; the rendered type name is elaborated.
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
