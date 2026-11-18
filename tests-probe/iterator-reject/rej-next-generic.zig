// error: iterator 'next' must have a concrete signature
// note: the payload type must be known when the for loop starts
// note: declared here
// The payload type must be known when the loop starts, so `next` may not have
// unresolved generic parameters.
const It = struct {
    fn next(self: *@This(), comptime T: type) ?T {
        _ = self;
        return null;
    }
};

pub fn main() void {
    for (It{}) |_| {}
}
