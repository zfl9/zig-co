// error: @yield outside zfn
const std = @import("std");
fn plain() void {
    @yield();
}
pub fn main() void {
    plain();
}
