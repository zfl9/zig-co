// A zero-width zcall result used in a field initializer of a runtime-bit composite return:
// the field pointer chain makes the caller's result location framed, so the continuation ends in
// a terminal ret_load that copies ret_frame_slot to the hidden result. That copy belongs to the normal
// done path, so the cancel guard must stay: a cancel cuts before it.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Mixed = struct { a: u32, b: void };

pub const ZContext = struct {
    pub const Result = Mixed;
    pub const ResumeArg = void;
};

zfn leaf() void {
    @yield();
}

zfn worker() Mixed {
    return .{ .a = 1, .b = zcall leaf() };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const normal = try @spawn(alloc, worker, .{});
    defer normal.free(alloc);
    while (normal.state == .yielded) @resume(normal, {});
    switch (normal.state) {
        .done => |value| if (value.a != 1) return error.WantOne,
        else => return error.WantDone,
    }

    const canceled = try @spawn(alloc, worker, .{});
    defer canceled.free(alloc);
    if (canceled.state != .yielded) return error.WantYielded;
    @cancel(canceled, {});
    while (canceled.state == .yielded) @resume(canceled, {});
    if (canceled.state != .canceled) return error.WantCanceled;
}
