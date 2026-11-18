// error: iterator 'next' must have a concrete signature
// note: the payload type must be known when the for loop starts
// note: declared here
// A concrete comptime-only signature is callable in a comptime context; an
// unresolved `anytype` receiver is not.
const It = struct {
    fn next(self: anytype) ?u32 {
        _ = self;
        return null;
    }
};

pub fn main() void {
    comptime {
        for (It{}) |_| {}
    }
}
