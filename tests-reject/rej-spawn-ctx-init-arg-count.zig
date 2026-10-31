// error: expected at most 1 tuple fields; found 2
// The fourth argument unpacks positionally into `init`'s declared parameters, and the pseudo-instruction
// that types it is built from the hook's signature, so a wrong argument count is caught by the tuple
// itself, at the argument expression, before the spawn site ever sees it.
const std = @import("std");
pub const ZTaskContext = struct {
    first: u32,
    second: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This(), first: u32) void {
        self.first = first;
        self.second = 0;
    }
};

zfn leaf() u32 {
    _ = @yield();
    return @task().ctx.first;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{}, .{ 1, 2 });
}
