// error: 'init' is not marked 'pub'
// note: declared here
// The spawn head calls `init` from code assembled by the lowering pass, not from the declaration's
// own file, so the hook has to be public like every other contract declaration. A private hook is
// rejected at the z site instead of being silently skipped.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;

    fn init(self: *@This()) void {
        _ = self;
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
