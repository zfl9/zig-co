// error: missing struct field: marker
// A context field that declares no default leaves the spawn site nothing to initialize the task's
// ctx field with, so the spawn is a compile error -- the very error a literal of that type with the
// field omitted reports, because that is the value the spawn site builds.
const std = @import("std");
pub const ZTaskContext = struct {
    marker: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn idle() u32 {
    _ = @yield();
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, idle, .{});
}
