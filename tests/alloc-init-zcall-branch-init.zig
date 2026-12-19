// Two initialization paths for the same local keep the allocation as the anchor: each branch
// stores a zcall result, so neither store dominates the other and the fail-closed verdict is a
// crossing into the frame. A merged if-expression has one static store after both suspended arms;
// that store dominates every use, so the initializing store anchors the local and it stays on the
// stack.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32) u32 {
    @yield();
    return v;
}

zfn branch_stores(flag: bool) u32 {
    var x: u32 = undefined;
    if (flag) {
        x = zcall leaf(20);
    } else {
        x = zcall leaf(21);
    }
    return x;
}

zfn merged_init(flag: bool) u32 {
    var x: u32 = if (flag) zcall leaf(30) else zcall leaf(31);
    _ = &x;
    return x;
}

fn run(comptime f: anytype, flag: bool, alloc: std.mem.Allocator) !u32 {
    const task = try @spawn(alloc, f, .{flag});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    return switch (task.state) {
        .done => |value| value,
        else => @panic("task did not finish"),
    };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    if (try run(branch_stores, true, alloc) != 20) @panic("branch init true");
    if (try run(branch_stores, false, alloc) != 21) @panic("branch init false");
    if (try run(merged_init, true, alloc) != 30) @panic("merged init true");
    if (try run(merged_init, false, alloc) != 31) @panic("merged init false");
}
