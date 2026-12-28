const std = @import("std");
const dep = @import("dep");

pub const module_marker = "main";

pub fn main() !void {
    if (!std.mem.eql(u8, @import("this").module_marker, module_marker))
        return error.SelfNamespaceMismatch;
    if (!std.mem.eql(u8, @import("internal.zig").marker(), module_marker))
        return error.SameModuleFileMismatch;
    if (!std.mem.eql(u8, dep.marker(), "dep"))
        return error.DependencyNamespaceMismatch;
    if (!std.mem.eql(u8, dep.internal_marker(), "dep"))
        return error.DependencyInternalMismatch;
    const source = @embedFile("this");
    if (std.mem.indexOf(u8, source, "pub const module_marker = \"main\";") == null)
        return error.EmbedThisNotModuleSource;
}
