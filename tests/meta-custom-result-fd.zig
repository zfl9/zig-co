// Expect: Sema passes (the custom ZContext trio) -> TODO (LLVM) (a non-void R leaf is lowerable now,
// blocked on the @resume = z_resume z instruction; once green it verifies the result-store done path).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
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
    var heap: Heap = .{};
    defer heap.deinit();
    var out: u32 = 0;
    const t = try @spawn(heap.allocator(), root, .{&out});
    defer settle_and_free(t, heap.allocator());
    @resume(t, .{ .fd = 1 });
}
