// An address in an atomic value position is published into the memory the operation writes, so the
// local it names has to be in the frame even when every use is in the declaring segment. The plain
// store of the same address into a tracked cell derives instead; only the value position escapes.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn publish() u32 {
    @yield();
    var local: u32 = 7;
    var slot: *u32 = &local;
    @atomicStore(*u32, &slot, &local, .seq_cst);
    return slot.* + local;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, publish, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |value| if (value != 14) @panic("atomic value escape"),
        else => @panic("task did not finish"),
    }
}
