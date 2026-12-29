// error: 'next' of type 'lib.zfor-private-next.It' is not marked 'pub'
// note: declared here
// A private zfn next is inaccessible from the loop site. Its non-optional return
// would fail zfor's signature check if that ran first; the shared accessibility check
// is earlier, so the privacy diagnostic wins.
const std = @import("std");
const private_next = @import("lib/zfor-private-next.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker() u32 {
    var it = private_next.It{};
    zfor (&it) |_| {}
    return 0;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa.allocator(), worker, .{});
}
