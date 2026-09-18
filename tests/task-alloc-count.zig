const std = @import("std");
// @spawn with a counting allocator: verifies the frame is heap-allocated (exactly one alloc, size >
// 0) and the parameters go by promotion
var calls: usize = 0;
var last_len: usize = 0;
fn countAlloc(_: *anyopaque, len: usize, _: std.mem.Alignment, _: usize) ?[*]u8 {
    calls += 1;
    last_len = len;
    const mem = std.heap.page_allocator.alloc(u8, len) catch return null;
    return mem.ptr;
}
fn countResize(_: *anyopaque, buf: []u8, _: std.mem.Alignment, new_len: usize, _: usize) bool {
    _ = buf;
    _ = new_len;
    return false;
}
fn countRemap(_: *anyopaque, buf: []u8, _: std.mem.Alignment, new_len: usize, _: usize) ?[*]u8 {
    _ = buf;
    _ = new_len;
    return null;
}
fn countFree(_: *anyopaque, buf: []u8, _: std.mem.Alignment, _: usize) void {
    std.heap.page_allocator.free(buf);
}
var count_vtable: std.mem.Allocator.VTable = .{
    .alloc = countAlloc,
    .resize = countResize,
    .remap = countRemap,
    .free = countFree,
};
var count_alloc: std.mem.Allocator = .{ .ptr = &calls, .vtable = &count_vtable };

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn worker(n: u32) u32 {
    _ = @yield();
    return n + 1;
}
pub fn main() !void {
    const rt = @spawn(count_alloc, worker, .{41}) catch return;
    // One suspension; drive exactly to completion (signals are gone).
    while (rt.state == .yielded) @resume(rt, .{});
    std.debug.print("calls={d} len={d} r={d}\n", .{ calls, last_len, rt.state.done });
    if (calls != 1) return error.AllocOnce;
    if (last_len == 0) return error.FrameNonzero;
    if (rt.state.done != 42) return error.ValueMismatch;
    // A task frame is never reclaimed (design item 1): here it is freed explicitly to avoid a leak.
    // The head carries the length exactly so that the freeing side needs no side channel (the spawn
    // scope is gone by then), and the allocator-reported length stays as the cross-check.
    if (rt.alloc_size != last_len) return error.AllocSizeMismatch;
    const bytes: []u8 = @as([*]u8, @ptrCast(rt))[0..rt.alloc_size];
    count_alloc.free(bytes);
}
