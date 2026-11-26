// error: @yield is not allowed outside a zfn
const std = @import("std");
fn ordinary_fn() void {
    @yield();
}
pub fn main() void {
    ordinary_fn();
}
