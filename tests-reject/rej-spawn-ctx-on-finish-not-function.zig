// error: ZContext.on_finish must be a function
// The pass emits a call to this declaration; a non-function member has no body to queue
// and no type to check against.
const std = @import("std");
pub const ZContext = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = void;

    pub const on_finish: u32 = 42;
};

zfn leaf() u32 {
    @yield();
    return @task().ctx.value;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{});
}
