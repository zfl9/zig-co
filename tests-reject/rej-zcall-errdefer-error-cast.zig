// error: error sets 'error{ZTaskCanceled}' and 'error{Other}' have no common errors
// `error.ZTaskCanceled` is a singleton cleanup-site capture set; @errorCast cannot escape it to
// a destination set with no common member.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn leaf() u32 {
    @yield();
    return 1;
}
zfn worker() u32 {
    errdefer |err| {
        const casted: error{Other} = @errorCast(err);
        _ = casted;
    }
    return zcall leaf();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    _ = task;
}
