// error: ZTaskContext.ResumeArg must be able to hold a value, found 'error{}'
// note: ResumeArg declared here
// A resume argument crosses the frame boundary in the other direction: the driver writes it into the
// head's `.resuming` payload from the argument of `@resume`/`@cancel`, and the suspended body reads
// it back. No expression forms an `error{}` argument, and a read of it is judged unreachable, so the
// declaration would produce a task that can be neither resumed nor cancelled. The same predicate
// (`Type.isNoReturn`) refuses `noreturn` here (`rej-ztask-resume-arg-noreturn.zig`); `void` or an
// empty struct spells "no resume value" and keeps both operations usable.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = error{};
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
