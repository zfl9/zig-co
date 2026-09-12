// error: @task outside z_fn
const std = @import("std");
fn plain() void {
    _ = @task();
}
pub fn main() void {
    plain();
}
