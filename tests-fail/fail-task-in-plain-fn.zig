const std = @import("std");
// expect-fail: @task 只能在 z_fn 内使用
fn plain() void {
    _ = @task();
}
pub fn main() void {
    plain();
}
