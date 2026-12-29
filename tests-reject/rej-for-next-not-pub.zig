// error: 'next' of type 'lib.for-private-next.It' is not marked 'pub'
// note: declared here
// The declaration is accessible to the type's file only; `for` needs to call it
// from the loop site, which is a different file. The message names the iterator
// type because the declaration name alone does not say where `next` lives.
const private_next = @import("lib/for-private-next.zig");

pub fn main() void {
    for (private_next.It{}) |_| {}
}
