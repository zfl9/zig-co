// error: 'next' of type 'lib.nonpub.It' is not marked 'pub'
// note: declared here
// The declaration is accessible to the type's file only; `for` needs to call it
// from the loop site, which is a different file. The message names the iterator
// type because the declaration name alone does not say where `next` lives.
const nonpub = @import("lib/nonpub.zig");

pub fn main() void {
    for (nonpub.It{}) |_| {}
}
