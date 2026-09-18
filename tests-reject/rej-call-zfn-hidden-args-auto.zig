// error: function is a z_fn; call it with 'z_call'
// Guard-bypass regression: the actor ABI appends three unnamed hidden parameters to the
// z_fn tail (task, frame, result; z_hidden_param_count = 3), so a caller that spells out
// all four arguments (1 user + 3 hidden) satisfies the stock arity check. The z_fn ban
// must still reject it -- it is arity-independent (zirCall bans ahead of its arity check,
// analyzeCall bans on any non-z_call operation).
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
    const r = @call(.auto, leaf, .{ 3, task_ptr, frame_ptr, result_ptr });
    std.debug.print("r={d}\n", .{r});
}
