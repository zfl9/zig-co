// error: @spawn requires a fourth argument when ZContext declares init
// An init hook with trailing parameters still requires the fourth argument tuple. Omitting it
// must be rejected at the spawn site instead of reaching the lowering pass with a call missing
// its constructor arguments.
const std = @import("std");

pub const ZContext = struct {
    value: u32,
    pub const Result = void;
    pub const ResumeArg = void;

    pub fn init(self: *@This(), value: u32) void {
        self.value = value;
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
