// error: ZTaskContext.ResumeArg must be able to hold a value, found 'noreturn'
// note: ResumeArg declared here
// A resume argument crosses the frame boundary in the other direction: the driver writes it into the
// head's `.resuming` payload from the argument of `@resume`/`@cancel`, and the suspended body reads
// it back. Neither builtin can form an argument of a type with no value, so accepting the declaration
// would produce a task that can be neither resumed nor cancelled -- strictly less than `void` or an
// empty struct, which spell "no resume value" and keep both operations usable.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = noreturn;
};

zfn leaf() u32 {
    _ = @yield();
    return 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa_state.allocator(), leaf, .{});
    _ = t;
}
