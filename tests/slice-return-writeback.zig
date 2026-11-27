// A zfn returns a slice and writes back to main's buffer (the write control for
// ret-slice-escape) --
// fill 99 and return; main verifies.

const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = []u32;
    pub const ResumeArg = struct {};
};

zfn fill_slice(buf: []u32) []u32 {
    _ = @yield();
    for (buf) |*b| b.* = 99;
    return buf;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    var buf: [4]u32 = .{ 1, 2, 3, 4 };
    const task = try @spawn(gpa, fill_slice, .{&buf});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    // the returned slice should point at main's buf (the write-back takes effect)
    const s = task.state.done;
    if (s.len != 4) return error.LenWant4;
    var ok = true;
    for (s) |v| {
        if (v != 99) ok = false;
    }
    if (!ok) return error.FillFailed;
    if (buf[0] != 99 or buf[3] != 99) return error.MainBufNotWritten;
    std.debug.print("ok: slice write-back\n", .{});
}
