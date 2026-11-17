// Expected: error: inline for cannot iterate an iterator
// `next` is private in another file, but the loop form is unsupported before any
// accessibility question: an inline loop would never emit the call.
const nonpub = @import("lib/nonpub.zig");

pub fn main() void {
    inline for (nonpub.It{}) |_| {}
}
