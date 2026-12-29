// A list node that must point at itself: no field default can express `prev = next = self`,
// because the value does not have an address until it is built. The hook is how a spawn site
// gets one -- it receives the head field's address, and it runs in the spawn prologue, so the
// node is already self-linked by the time the worker reads it, and still is after the head has
// been parked in the frame across the suspension.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Node = struct {
    prev: *Node,
    next: *Node,

    pub fn init(self: *@This()) void {
        self.prev = self;
        self.next = self;
    }
};

pub const ZContext = struct {
    node: Node,
    seed: u32,
    pub const Result = void;
    pub const ResumeArg = void;

    pub fn init(self: *@This(), seed_value: u32) void {
        self.node.init();
        self.seed = seed_value;
    }
};

var self_reference_ok: bool = false;

zfn worker() void {
    const node = &@task().ctx.node;
    self_reference_ok = node.prev == node and node.next == node;
    @yield();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{}, .{4242});
    defer task.free(alloc);
    if (!self_reference_ok) return error.NodeNotSelfLinked;
    // Read back after the suspension, from outside the worker entirely.
    const node = &task.ctx.node;
    if (node.prev != node or node.next != node) return error.LinksDriftedWhileParked;
    if (task.ctx.seed != 4242) return error.ConstructorArgumentLost;
    while (task.state == .yielded) @resume(task, {});
}
