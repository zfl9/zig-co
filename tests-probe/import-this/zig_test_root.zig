const std = @import("std");

pub const module_marker = "zig-test-main";

test "@import(\"this\") selects the current module source under zig test" {
    try std.testing.expectEqualStrings(module_marker, @import("this").module_marker);
    try std.testing.expect(@import("root") != @import("this"));
}
