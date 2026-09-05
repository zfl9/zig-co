// L2c 最小 cancel：void R＋空 ResumeArg；双 yield leaf。
// cancel 驱动到下一挂起点＋canceling 置位；二次 cancel 跳过驱动仍 yielded
// （若重驱则会跑完变终局——可观测区分，spec §5.5 幂等）；最后 resume 收尾：
// actor done ＋ canceling=true → 终局 .canceled（用户语义：@resume 查 canceling）。
// 期望：链接成功，RUN=0。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {};
};

z_fn leaf() void {
    _ = @yield();
    _ = @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    @cancel(t, .{});
    if (!t.canceling) return error.NotCanceling;
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @cancel(t, .{});
    if (!t.canceling) return error.NotCanceling2;
    switch (t.state) {
        .yielded => {},
        else => return error.DroveAgain,
    }
    @resume(t, .{});
    switch (t.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
}
