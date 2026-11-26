// error: @task is not allowed outside a zfn
const std = @import("std");
fn ordinary_fn() void {
    _ = @task();
}
pub fn main() void {
    ordinary_fn();
}
