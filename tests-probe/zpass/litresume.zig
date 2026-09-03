// 期望：Sema 通过 → TODO (LLVM): z_call marker reached codegen (z_lower NYI)
// 路径：@resume/@cancel 匿名 struct 字面量直传（z_resume_arg_ty 作 rl）。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {
        fd: u32,
    };
};

z_fn leaf() void {
    _ = @yield();
}

z_fn comp() void {
    z_call leaf();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    @resume(t, .{ .fd = 41 });
    @cancel(t, .{ .fd = 0 });
}
