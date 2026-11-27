// error: 'on_finish' is not marked 'pub'
// note: declared here
// The terminal hook is called by the lowering pass through the nav Sema publishes, from code that
// does not live in the context's file. A private declaration would be invisible to that call site,
// so the contract requires it to be public; leaving it private is refused at the z site.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;

    fn on_finish(self: *@This(), task: *@Task()) void {
        _ = self;
        _ = task;
    }
};

zfn worker() u32 {
    @yield();
    return 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), worker, .{});
}
