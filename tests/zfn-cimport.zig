// @cImport C interop across a suspend (a real network program wrapping a C library) --
// using abs() from the system libc header (stdio.h): calling a C function across a suspend.
// Note: a relative @cInclude path reports "libc headers not available" by mistake in the z fork
// (the path-resolution failure path); absolute paths and system headers work.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const c = @cImport({
    @cInclude("stdlib.h");
});

pub const ZTaskContext = struct {
    pub const Result = i32;
    pub const ResumeArg = struct {};
};
zfn cabs(v: i32) i32 {
    _ = @yield();
    return c.abs(v);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, cabs, .{-42});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 42) return error.Want42;
    std.debug.print("ok: cimport abs\n", .{});
}
