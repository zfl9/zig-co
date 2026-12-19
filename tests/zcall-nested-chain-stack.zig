// A three-level nested argument chain whose outer result is consumed in the same segment after
// the final call: h delivers into g's setup, g into f's setup, and f into the post-call add, with
// no suspension between each result and its read. All three call-result sites stay in the shared
// entry-zone stack slot.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn h(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn g(v: u32) u32 {
    @yield();
    return v * 2;
}

zfn f(v: u32) u32 {
    @yield();
    return v + 3;
}

zfn worker() u32 {
    const res = zcall f(zcall g(zcall h(1)));
    const sum = res + 10;
    return sum;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != 17) @panic("nested chain result"),
        else => @panic("task did not finish"),
    }
}
