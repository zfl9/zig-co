// error: inline for cannot iterate an iterator
// note: use 'for'; a comptime block executes it at comptime without unrolling
// `next` is private in another file, but the loop form is unsupported before any
// accessibility question: an inline loop would never emit the call.
const private_next = @import("lib/for-private-next.zig");

pub fn main() void {
    inline for (private_next.It{}) |_| {}
}
