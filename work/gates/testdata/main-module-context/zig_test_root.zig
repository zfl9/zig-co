const std = @import("std");

pub const module_marker = "zig-test-main";

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u16;
};

test "main module ZContext and current-module import under zig test" {
    try std.testing.expect(@Task().Result == u32);
    try std.testing.expect(@Task().ResumeArg == u16);
    try std.testing.expectEqualStrings(module_marker, @import("this").module_marker);
    try std.testing.expect(@import("root") != @import("this"));
    const source = @embedFile("this");
    try std.testing.expect(std.mem.indexOf(u8, source, "pub const module_marker") != null);
}
