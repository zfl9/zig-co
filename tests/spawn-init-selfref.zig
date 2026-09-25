// A list node that must point at itself: no field default can express `prev = next = self`,
// because the value does not have an address until it is built. The hook is how a spawn site
// gets one -- it receives the head field's address, and it runs in the spawn prologue, so the
// node is already self-linked by the time the actor reads it, and still is after the head has
// been parked in the frame across the suspension.
const std = @import("std");

const Node = struct {
    prev: *Node,
    next: *Node,

    pub fn init(self: *@This()) void {
        self.prev = self;
        self.next = self;
    }
};

pub const ztask_traits = struct {
    node: Node,
    seed: u32,
    pub const Result = void;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This(), seed_value: u32) void {
        self.node.init();
        self.seed = seed_value;
    }
};

var selfref_ok: bool = false;

z_fn actor() void {
    const node = &@task().userdata.node;
    selfref_ok = node.prev == node and node.next == node;
    _ = @yield();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const root = try @spawn(gpa, actor, .{}, .{4242});
    if (!selfref_ok) return error.NodeNotSelfLinked;
    // Read back after the suspension, from outside the actor entirely.
    const node = &root.userdata.node;
    if (node.prev != node or node.next != node) return error.LinksDriftedWhileParked;
    if (root.userdata.seed != 4242) return error.ConstructorArgumentLost;
    while (root.state == .yielded) @resume(root, .{});
}
