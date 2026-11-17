// error: function is a zfn; call it with 'zcall'
// Control for rej-call-zfn-hidden-args-auto: the same hand-supplied hidden parameters through
// an ordinary call. An ordinary call cannot even spell the unnamed parameters, and the zfn ban in
// zirCall runs before the argument-count check, so the argument count never matters here.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

pub fn main() !void {
    const task_ptr: *anyopaque = undefined;
    const frame_ptr: *anyopaque = undefined;
    const result_ptr: ?*anyopaque = null;
    const r = leaf(3, task_ptr, frame_ptr, result_ptr);
    std.debug.print("r={d}\n", .{r});
}
