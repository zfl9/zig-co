// Atomic accesses to a local in the segment that declares it are synchronous accesses: they read
// and write the storage in place, so the local stays on the stack. The pointer operand takes the
// same state rules as a plain load, which is why the atomic read of a cell derives its contents.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn atomic_ops() u32 {
    @yield();
    var cell: u32 = 7;
    const loaded = @atomicLoad(u32, &cell, .monotonic);
    @atomicStore(u32, &cell, loaded + 1, .monotonic);
    const previous = @atomicRmw(u32, &cell, .Add, 2, .monotonic);
    const exchanged = @cmpxchgStrong(u32, &cell, 10, 9, .monotonic, .monotonic);
    return cell + previous + (exchanged orelse 0);
}

zfn cell_load() u32 {
    @yield();
    var target: u32 = 11;
    var slot: *u32 = &target;
    const alias = @atomicLoad(*u32, &slot, .monotonic);
    alias.* += 1;
    return target;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    {
        const t = try @spawn(alloc, atomic_ops, .{});
        defer t.free(alloc);
        while (t.state == .yielded) @resume(t, {});
        switch (t.state) {
            .done => |value| if (value != 17) @panic("atomic same-segment ops"),
            else => @panic("task did not finish"),
        }
    }
    {
        const t = try @spawn(alloc, cell_load, .{});
        defer t.free(alloc);
        while (t.state == .yielded) @resume(t, {});
        switch (t.state) {
            .done => |value| if (value != 12) @panic("atomic cell load"),
            else => @panic("task did not finish"),
        }
    }
}
