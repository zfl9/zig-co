// error: @task 只能在 z_fn 内使用
const std = @import("std");
fn plain() void {
    _ = @task();
}
pub fn main() void {
    plain();
}
