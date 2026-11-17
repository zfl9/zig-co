// error: 'zfor' operand has no 'next' method
// note: zfor requires next as 'zfn (Self) ?T', 'zfn (*Self) ?T' or 'zfn (*const Self) ?T'
// A zfor needs an iterator protocol member; this pin keeps the no-next diagnostic on the zfor
// path instead of falling back to the ordinary for's indexable-operand message.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const NoNext = struct {
    at: u32 = 0,
};

zfn worker() u32 {
    var it = NoNext{};
    zfor (&it) |_| {}
    return 0;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa.allocator(), worker, .{});
}
