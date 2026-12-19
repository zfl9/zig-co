// One function exercises all three block-parameter origins through the unified table: a source
// `.block(u32)` join whose value crosses the `@yield` (spilling to its frame slot), a loop-switch
// head whose dispatch value stays direct, and two stack-parameter merge labels at zcall sites
// that stay direct pointer phis. The runtime result checks every path.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(a: u32, b: u32) u32 {
    const sum = a +% b;
    @yield();
    return sum;
}

zfn worker(seed: u32) u32 {
    const block_value = blk: {
        if (seed == 0) break :blk @as(u32, 1);
        break :blk @as(u32, 2);
    };
    var out: u32 = 0;
    var phase: u32 = seed & 1;
    sw: switch (phase) {
        0 => {
            const first = @as(u32, zcall leaf(seed +% 10, block_value));
            out +%= first;
            phase = 1;
            continue :sw phase;
        },
        1 => {
            const second = @as(u32, zcall leaf(seed +% 20, block_value));
            out +%= second;
        },
        else => unreachable,
    }
    return out +% block_value;
}

fn run(seed: u32, want: u32) !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{seed});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    const got = switch (task.state) {
        .done => |value| value,
        else => return error.NotDone,
    };
    if (got != want) return error.ValueMismatch;
}

pub fn main() !void {
    try run(0, 33);
    try run(6, 48);
    try run(5, 29);
}
