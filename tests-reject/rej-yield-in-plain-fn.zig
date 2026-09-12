// error: @yield outside z_fn
const std = @import("std");
fn plain() void {
    @yield();
}
pub fn main() void {
    plain();
}
