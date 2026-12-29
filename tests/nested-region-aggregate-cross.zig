const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Pair = struct { a: u32, b: u32 };

zfn leaf() u32 {
    @yield();
    return 5;
}

// A mutable aggregate local defined inside a loop body and read after a suspension in the same
// region; the store and reload stay inside the region's body and the slot is a two-field struct.
// `pair.b *= 2` keeps the local a real alloc. Expect done == 30.
zfn worker() u32 {
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        var pair = Pair{ .a = i, .b = i + 1 };
        pair.b *= 2;
        const v = zcall leaf();
        total += pair.a + pair.b + v;
    }
    return total;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Re-driving a done task is UB, so drive exactly to completion.
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 30) {
        std.debug.print("got {d}\n", .{task.state.done});
        return error.Want30;
    }
    std.debug.print("ok {d}\n", .{task.state.done});
}
