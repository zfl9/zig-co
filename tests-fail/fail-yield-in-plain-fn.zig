// error: @yield 只能在 z_fn 内使用
const std = @import("std");
fn plain() void {
    @yield();
}
pub fn main() void {
    plain();
}
