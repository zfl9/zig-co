// A standard-library iterator, `std.mem.splitScalar`, drives `for` directly.
// It is the shape the proposal recommends for new APIs: the optional is outside
// and the payload (`[]const u8`) is an ordinary value.
// Coverage: slice payload stored in the loop's payload slot; a temporary
// iterator; the same named-borrow shape inside a function evaluated at comptime.
const std = @import("std");
const assert = @import("lib/assert.zig").assert;

fn countParts(text: []const u8) usize {
    var it = std.mem.splitScalar(u8, text, ',');
    var count: usize = 0;
    for (&it) |_| count += 1;
    return count;
}

fn firstPart(text: []const u8) []const u8 {
    for (std.mem.splitScalar(u8, text, ',')) |part| return part;
    unreachable;
}

pub fn main() void {
    assert(countParts("a,b,c") == 3, @src());
    assert(countParts("") == 1, @src());
    assert(std.mem.eql(u8, firstPart("alpha,beta"), "alpha"), @src());

    comptime {
        if (countParts("one,two,three") != 3) @compileError("comptime split count");

        var total: usize = 0;
        for (std.mem.splitScalar(u8, "one,two", ',')) |part| total += part.len;
        if (total != 6) @compileError("comptime split lengths");
    }
}
