// error: @spawn requires a fourth argument when ZContext declares init
// A valid init hook makes the fourth argument mandatory even when init takes no trailing
// parameters: the explicit empty tuple is what selects the constructor shape, and omitting it
// must reject at the spawn site instead of treating it as no arguments.
const std = @import("std");

pub const ZContext = struct {
    counter: u32,
    pub const Result = void;
    pub const ResumeArg = void;

    pub fn init(self: *@This()) void {
        self.counter = 0;
    }
};

zfn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{});
}
