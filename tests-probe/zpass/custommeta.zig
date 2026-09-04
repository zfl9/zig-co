// 期望：Sema 通过（自定义 ztask_meta 三件套）→ TODO (LLVM)（非 void R leaf 已可 lower，
// 卡 @resume=z_resume marker，L2c；复绿后即验证 result-store done 路径）。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {
        fd: u32,
    };
    timer: ?u64 = null,
};

z_fn root(out: *u32) u32 {
    _ = out;
    _ = @yield();
    return 7;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var out: u32 = 0;
    const t = try @spawn(gpa.allocator(), root, .{&out});
    @resume(t, .{ .fd = 1 });
}
