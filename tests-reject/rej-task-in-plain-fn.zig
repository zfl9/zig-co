// error: @task outside zfn
const std = @import("std");
fn plain() void {
    _ = @task();
}
pub fn main() void {
    plain();
}
