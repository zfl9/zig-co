// A discarded zero-width zcall whose continuation is the implicit zero-width return: the return
// stores nothing and the done path has no caller code or result to deliver, so the cancel guard
// is elided even though the ret operand is not the call site itself.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};

zfn leaf() void {
    @yield();
}

zfn worker() void {
    zcall leaf();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const normal = try @spawn(alloc, worker, .{});
    defer normal.free(alloc);
    while (normal.state == .yielded) @resume(normal, {});
    if (normal.state != .done) return error.WantDone;

    const canceled = try @spawn(alloc, worker, .{});
    defer canceled.free(alloc);
    if (canceled.state != .yielded) return error.WantYielded;
    @cancel(canceled, {});
    while (canceled.state == .yielded) @resume(canceled, {});
    if (canceled.state != .canceled) return error.WantCanceled;
}
