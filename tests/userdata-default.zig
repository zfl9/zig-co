// The task head's user data field holds a value of the module's `ztask_traits` type, so the spawn
// site initializes it with that type's own default field values -- the value a literal of that type
// with no field named would hold. The marker is deliberately neither zero nor 0xaa (the byte Debug
// and ReleaseSafe fill undefined memory with), so a zeroed or poison-filled head cannot pass this
// test by accident.

const std = @import("std");
pub const ztask_traits = struct {
    marker: u32 = 0x5A5A5A5A,
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn read_marker() u32 {
    // Suspend first: the value must survive the frame round trip, not only the head init.
    _ = @yield();
    return @task().userdata.marker;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, read_marker, .{});
    // Written before the first actor call, so it is observable without any resume.
    if (rt.userdata.marker != 0x5A5A5A5A) return error.UserdataNotDefault;
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 0x5A5A5A5A) return error.UserdataLostAcrossResume;
}
