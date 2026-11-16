// Expected: error: value with comptime-only type 'type' depends on runtime control flow
// `next` returns `?type`; the payload has no runtime representation, so the loop
// cannot be a runtime loop even though the iterator object has runtime state.
const It = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?type {
        self.at += 1;
        if (self.at > 2) return null;
        return u32;
    }
};

pub fn main() void {
    for (It{}) |T| {
        _ = T;
    }
}
