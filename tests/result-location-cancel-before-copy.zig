// A caller assigns a composite zcall result into a global destination. The callee early-writes its
// result-location frame slot before yielding, and the caller is cancelled while parked there. The
// cancel guard must cut the caller's source store before the destination copy; the global keeps its
// pre-call value and the task ends `.canceled`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var destination: Pair = .{ .a = 7, .b = 9 };

zfn make() Pair {
    return .{ .a = 1, .b = blk: {
        @yield();
        break :blk 2;
    } };
}

zfn worker() u32 {
    destination = zcall make();
    return 0;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), worker, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.WantParked;
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .canceled) return error.WantCanceled;
    if (destination.a != 7 or destination.b != 9) return error.CanceledStoreWroteDestination;
}
