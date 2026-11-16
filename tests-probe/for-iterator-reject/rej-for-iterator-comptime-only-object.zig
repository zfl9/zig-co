// Expected: error: value with comptime-only type '<iterator type>' depends on runtime control flow
// The iterator value has no runtime representation; a runtime `for` needs its
// state in a runtime slot, so the loop must live in a comptime context.
var cursor: u32 = 0;

const It = struct {
    // A field of a comptime-only type makes the whole struct comptime-only.
    end: comptime_int,

    fn next(self: *@This()) ?u32 {
        _ = self;
        if (cursor == 2) return null;
        const value = cursor;
        cursor += 1;
        return value;
    }
};

pub fn main() void {
    for (It{ .end = 2 }) |_| {}
}
