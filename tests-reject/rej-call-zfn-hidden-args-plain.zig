// error: function is a z_fn; call it with 'z_call'
// Control for rej-call-zfn-hidden-args-auto: the same hand-supplied hidden parameters through
// a plain call. A plain call cannot even spell the unnamed parameters, and the z_fn ban in
// zirCall runs before the arity check, so the argument count never matters here.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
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
