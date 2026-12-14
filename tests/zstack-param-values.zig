// Runtime values for the stack-passed parameter path. Each callee reads its parameters before
// its first suspension and returns a local computed from them after resume, so every parameter is
// no-crossing (`stack`) and the tuple must not be read on the resume path. The caller has two
// non-empty sites whose tuples differ in size and alignment (the largest tuple has alignment 8,
// while the strictest tuple asks for alignment 16), plus an empty-tuple site that passes null.
// A root zfn spawned directly also receives its no-crossing parameters through the spawn first
// drive's tuple. The frame-reading control at the end verifies that a cross-suspend parameter
// still takes the persistent frame path.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

fn checkTask(task: anytype, alloc: std.mem.Allocator, want: u32) !void {
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    const got = switch (task.state) {
        .done => |value| value,
        else => return error.NotDone,
    };
    if (got != want) return error.ValueMismatch;
}

zfn big_leaf(a: u8, b: u64, c: u32) u32 {
    const acc: u32 = @as(u32, a) +% @as(u32, @truncate(b)) +% c;
    @yield();
    return acc;
}

zfn vec_leaf(v: @Vector(4, u32)) u32 {
    const acc: u32 = v[0] +% v[1] *% 2 +% v[2] *% 3 +% v[3] *% 4;
    @yield();
    return acc;
}

zfn empty_leaf() u32 {
    @yield();
    return 7;
}

zfn frame_leaf(k: u32) u32 {
    @yield();
    return k +% 1;
}

zfn caller() u32 {
    const a = @as(u32, zcall big_leaf(0x12, 0x34, 5));
    const b = @as(u32, zcall vec_leaf(@Vector(4, u32){ 1, 2, 3, 4 }));
    const e = @as(u32, zcall empty_leaf());
    return a +% b +% e;
}

zfn root_params(x: u8, y: u64) u32 {
    const acc: u32 = @as(u32, x) +% @as(u32, @truncate(y));
    @yield();
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    // big_leaf: 0x12 + 0x34 + 5 = 18 + 52 + 5 = 75
    // vec_leaf: 1 + 4 + 9 + 16 = 30
    // empty_leaf: 7; caller: 75 + 30 + 7 = 112
    const caller_task = try @spawn(alloc, caller, .{});
    try checkTask(caller_task, alloc, 112);

    const root_task = try @spawn(alloc, root_params, .{ 9, 40 });
    try checkTask(root_task, alloc, 49);

    const frame_task = try @spawn(alloc, frame_leaf, .{41});
    try checkTask(frame_task, alloc, 42);
}
