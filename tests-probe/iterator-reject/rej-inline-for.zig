// error: inline for cannot iterate an iterator
// note: use a normal for; a comptime block executes it at comptime without unrolling
// `inline for` unrolls by index; an iterator terminates through `next` and has
// no length. A normal `for` in a comptime block runs it at comptime.
const It = struct {
    at: u32 = 0,

    pub fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

pub fn main() void {
    inline for (It{}) |_| {}
}
