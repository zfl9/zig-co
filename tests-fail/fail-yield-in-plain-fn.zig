const std = @import("std");
// expect-fail: @yield 只能在 z_fn 内使用
fn plain() void {
    @yield();
}
pub fn main() void {
    plain();
}
