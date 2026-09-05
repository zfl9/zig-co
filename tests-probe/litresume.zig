// 期望：链接成功，RUN=0（compositor＋字面量 resume/cancel 全链）。
// 路径：@resume/@cancel 匿名 struct 字面量直传（z_resume_arg_ty 作 rl）；main spawn comp，
// resume 驱动 comp z_call → leaf，cancel 同链；fd 经 z_call 无参透传（comp 无参转发）。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {
        fd: u32,
    };
};

z_fn leaf() void {
    _ = @yield();
    _ = @yield();
}

z_fn comp() void {
    z_call leaf();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    @resume(t, .{ .fd = 41 });
    // 门卫（drive 入口要求 state==.yielded）：leaf 双 yield——spawn 停 yield1，
    // 首 resume 跑 seg1 停 yield2（仍 yielded），@cancel 内嵌 drive 合法，
    // 跑 seg2 至 done＋canceling → .canceled（l2c-cancel-min 同款双 yield 结构）。
    @cancel(t, .{ .fd = 0 });
}
