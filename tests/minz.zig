const std = @import("std");
z_fn counter(limit: u32) void {
    @yield();
    _ = limit;
}
pub fn main() void {
    const root = z_spawn counter(3);
    _ = root;
}
