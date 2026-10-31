// error: function is a zfn; call it with 'zcall'
// Guard-bypass regression: the zfn ABI appends three unnamed hidden parameters to the
// zfn tail (task, frame, result; z_hidden_param_count = 3), so a caller that spells out
// all four arguments (1 user + 3 hidden) satisfies the stock argument-count check. The zfn ban
// must still reject it -- it is argument-count-independent (zirCall bans ahead of its argument-count check,
// analyzeCall bans on any non-zcall operation).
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
    const r = @call(.auto, leaf, .{ 3, task_ptr, frame_ptr, result_ptr });
    std.debug.print("r={d}\n", .{r});
}
