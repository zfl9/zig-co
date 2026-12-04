// error: @intCast must have a known result type
// note: result type is unknown due to anytype parameter
//
// A type query operand may have generic poison as its type when an `anytype` parameter is
// instantiated without a resolvable argument type. That must stay a diagnostic: the resolver
// reports it instead of reaching `resolveType`'s unwrap panic. The argument's own diagnostic is
// the first error; the point of the case is that the matrix verdict is REJECT, never CRASH.
fn query(x: anytype) usize {
    return @sizeOf(x);
}

export fn entry() void {
    _ = query(@intCast(1));
}

pub fn main() void {}
