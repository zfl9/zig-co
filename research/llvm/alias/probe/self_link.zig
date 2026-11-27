// Frame-address probe: the self-referential local the language documents as safe.
//
// `node` is frame-resident and `node.prev`/`node.next` hold its own frame address, written before
// the suspension and reloaded after it (docs/discussions/2026-10-26-self-referential-locals-across-suspend.md
// section 3.3: the `&node` uses are rewritten to the frame slot address). `node.next.val = 7` thus
// writes the frame through a pointer loaded from the frame, which the LangRef does not count as
// "based on" the frame parameter. With `noalias` on that parameter the optimizer eliminates the
// second copy of `node` and returns 505 instead of 507.
//
// Build: `lib` symlinks to tests/lib (the tests-probe convention); the compiler is the tree's
// stage3 build, so run from the tree root with the project cache variables. See
// research/llvm/alias/README.md for the reproduction commands.

const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Node = struct { prev: *Node, next: *Node, val: u32 };

zfn self_link() u32 {
    var node: Node = undefined;
    node.prev = &node;
    node.next = &node;
    node.val = 5;
    @yield();
    const a = node.val;
    node.next.val = 7;
    const b = node.val;
    return a * 100 + b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, self_link, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |rv| {
            if (rv != 507) {
                std.debug.print("got {d}, want 507\n", .{rv});
                return error.AliasFolded;
            }
        },
        else => return error.NotDone,
    }
    std.debug.print("ok\n", .{});
}
