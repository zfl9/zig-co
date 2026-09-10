// error: @task is only allowed inside a z_fn
const std = @import("std");
fn plain() void {
    _ = @task();
}
pub fn main() void {
    plain();
}
