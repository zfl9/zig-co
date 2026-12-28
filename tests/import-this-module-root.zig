// @import("this") returns the current module's own source namespace. Every file in the module
// sees the same namespace, including the module entry source itself, and @embedFile("this")
// reads that same source.
const std = @import("std");
const helper = @import("lib/import_this_helper.zig");

pub const module_marker: u32 = 0x2A;

pub fn main() !void {
    if (@import("this").module_marker != module_marker) return error.EntryNamespaceMismatch;
    if (helper.marker() != module_marker) return error.HelperNamespaceMismatch;
    const source = @embedFile("this");
    if (std.mem.indexOf(u8, source, "pub const module_marker: u32 = 0x2A;") == null) {
        return error.EmbedThisNotModuleSource;
    }
}
