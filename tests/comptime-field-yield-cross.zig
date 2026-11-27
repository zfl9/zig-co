const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A4: comptime field access @field/@hasField followed by @yield (P2)
const S = struct { x: u32, y: u32 };
zfn worker() u32 {
    const s = S{ .x = 5, .y = 7 };
    const field = comptime "x";
    const v = @field(s, field);
    @yield();
    const has = @hasField(S, "y");
    const w = if (has) s.y else 0;
    return v + w;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), worker, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 12) return error.ComptimeFieldFail;
}
