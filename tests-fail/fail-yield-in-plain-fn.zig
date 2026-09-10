// error: @yield is only allowed inside a z_fn
const std = @import("std");
fn plain() void {
    @yield();
}
pub fn main() void {
    plain();
}
