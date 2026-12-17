// A `zcall` result delivered by a loop-switch dispatch and read twice in the case body before the
// dispatch. All three readers (the two arithmetic uses and the dispatch operand) sit behind the
// call continuation; the loop back edge crosses the call's suspend point, so the general grouping
// gives each reader its own load (`readers=3 loads=3`) instead of sharing at the earlier reader.
// The switch head's loop-switch slot load is separate storage from the call-result stack slot.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child(x: u32) u32 {
    @yield();
    return x;
}

zfn worker() u32 {
    var acc: u32 = 1;
    sw: switch (@as(u32, 0)) {
        0 => {
            const r = zcall child(5);
            acc +%= r;
            acc ^= r;
            continue :sw r;
        },
        5 => {},
        else => {},
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    // 1 + 5 = 6, then 6 ^ 5 = 3: both reads have to see the same call result.
    if (task.state.done != 3) @panic("the dispatch delivery's shared load changed the value");
}
