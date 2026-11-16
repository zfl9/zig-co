// Expected: error: 'next' is not marked 'pub'
// The declaration is accessible to the type's file only; `for` needs to call it
// from the loop site, which is a different file.
const nonpub = @import("lib/nonpub.zig");

pub fn main() void {
    for (nonpub.It{}) |_| {}
}
