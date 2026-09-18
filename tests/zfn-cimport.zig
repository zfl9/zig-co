// [R2 graduated] @cImport C interop across a suspend (a real network program wrapping a C library) --
// using abs() from the system libc header (stdio.h): calling a C function across a suspend.
// Note: a relative @cInclude path reports "libc headers not available" by mistake in the z fork
// (the path-resolution failure path); absolute paths and system headers work -- proven in R2.
const std = @import("std");
const c = @cImport({
    @cInclude("stdlib.h");
});

pub const ztask_traits = struct {
    pub const ResultType = i32;
    pub const ResumeArg = struct {};
};
z_fn cabs(v: i32) i32 {
    _ = @yield();
    return c.abs(v);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, cabs, .{-42});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 42) return error.Want42;
    std.debug.print("ok: cimport abs\n", .{});
}
