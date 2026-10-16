// Expect: Sema passes (the custom ZTaskContext trio) -> TODO (LLVM) (a non-void R leaf is lowerable now,
// blocked on the @resume = z_resume pseudo-instruction; once green it verifies the result-store done path).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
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
