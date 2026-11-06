// error: inline assembly input 'e' has type
const std = @import("std");
const Empty = enum {};
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = Empty;
};

zfn f() u32 {
    const e: Empty = @yield();
    asm volatile (""
        :
        : [e] "r" (e),
    );
    return 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const task = try @spawn(gpa.allocator(), f, .{});
    _ = task;
}
