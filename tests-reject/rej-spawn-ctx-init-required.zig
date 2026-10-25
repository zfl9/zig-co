// error: @spawn takes a fourth argument only when ZTaskContext declares init
// The fourth argument is the constructor's argument tuple, not a ctx value: a context type
// without `init` builds its head from the type's default field values and has nowhere to put a
// value supplied at the spawn site.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf() u32 {
    _ = @yield();
    return 0;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{}, .{});
}
