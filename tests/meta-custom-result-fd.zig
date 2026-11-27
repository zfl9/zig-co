// Expect: Sema passes (the custom ZTaskContext trio) -> TODO (LLVM) (a non-void R leaf is lowerable now,
// blocked on the @resume = z_resume z instruction; once green it verifies the result-store done path).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {
        fd: u32,
    };
    timer: ?u64 = null,
};

zfn root(out: *u32) u32 {
    _ = out;
    _ = @yield();
    return 7;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    var out: u32 = 0;
    const t = try @spawn(gpa.allocator(), root, .{&out});
    defer settle_and_free(t, gpa.allocator());
    @resume(t, .{ .fd = 1 });
}
