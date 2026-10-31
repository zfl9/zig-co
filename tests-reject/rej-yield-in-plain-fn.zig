// error: @yield is not allowed outside a zfn
const std = @import("std");
fn plain() void {
    @yield();
}
pub fn main() void {
    plain();
}
