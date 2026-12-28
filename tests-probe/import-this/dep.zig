pub const module_marker = "dep";

pub fn marker() []const u8 {
    return @import("this").module_marker;
}

pub fn internal_marker() []const u8 {
    return @import("dep_internal.zig").marker();
}
