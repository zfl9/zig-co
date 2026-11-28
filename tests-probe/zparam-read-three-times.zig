// A parameter read several times in one block, behind a suspension so the reads go through the frame
// slot: the parameter half of the placement gives each reader its own load, so the module carries one
// load per use -- in `pre` and in `opt`, because LLVM's Debug pipeline does not merge them. The
// frame-slot half groups same-body readers, which is the step this probe measures the absence of.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(p: u32) u32 {
    _ = @yield();
    return p + p * 2 + p * 3;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{5});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    // 5 + 10 + 15 = 30.
    if (t.state.done != 30) return error.ValueMismatch;
}
