// [R3 graduated] A z_fn returns a slice and writes back to main's buffer (the write control for
// ret-slice-escape) --
// fill 99 and return; main verifies.

const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = []u32;
    pub const ResumeArg = struct {};
};

z_fn fill_slice(buf: []u32) []u32 {
    _ = @yield();
    for (buf) |*b| b.* = 99;
    return buf;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    var buf: [4]u32 = .{ 1, 2, 3, 4 };
    const rt = try @spawn(gpa, fill_slice, .{&buf});
    while (rt.state == .yielded) @resume(rt, .{});
    // the returned slice should point at main's buf (the write-back takes effect)
    const s = rt.state.done;
    if (s.len != 4) return error.LenWant4;
    var ok = true;
    for (s) |v| {
        if (v != 99) ok = false;
    }
    if (!ok) return error.FillFailed;
    if (buf[0] != 99 or buf[3] != 99) return error.MainBufNotWritten;
    std.debug.print("ok: slice write-back\n", .{});
}
