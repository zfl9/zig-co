const std = @import("std");
pub fn main() void {
    const n = 40 + 2;
    if (n != 42) @panic("plain zig arithmetic broken");
    std.debug.print("hi {d}\n", .{n});
}
