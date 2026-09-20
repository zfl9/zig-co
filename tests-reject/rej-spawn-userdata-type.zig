// error: expected type 'rej-spawn-userdata-type.ztask_traits', found 'comptime_int'
// The user data argument is analyzed against the traits type (AstGen hands it that result location
// through a marker), so a value of another type is refused by the argument's own coercion, with the
// traits declaration named as the type it wanted. Nothing has to special-case this in the spawn
// path: the head field's type is simply not negotiable. The name carries the file because the traits
// declaration lives in this case's root file, which is how the compiler renders any root decl.
const std = @import("std");
pub const ztask_traits = struct {
    marker: u32 = 7,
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
    _ = try @spawn(gpa, idle, .{}, 5);
}
