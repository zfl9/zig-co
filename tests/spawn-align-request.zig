const std = @import("std");
// [b1 allocation alignment] One allocation holds the task head and the frame trailing it, so
// `@spawn` has to request the alignment of both halves. A counting allocator records what the pass
// asked for: the request must always cover `@alignOf(@Task())`, and it must cover the frame when a
// vector parameter makes the frame ask for more than the head does (a vector parameter lives in the
// frame). Before this change the helper called `alloc(u8, n)`, which promises byte alignment only,
// while the pass reached the head through a `*Task` claiming the task's natural alignment, and the
// address itself had to satisfy that claim.
var allocs: usize = 0;
var last_align: usize = 0;
fn countAlloc(_: *anyopaque, len: usize, ptr_align: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
    allocs += 1;
    last_align = ptr_align.toByteUnits();
    return std.heap.page_allocator.rawAlloc(len, ptr_align, ret_addr);
}
fn countResize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
    return false;
}
fn countRemap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
    return null;
}
fn countFree(_: *anyopaque, buf: []u8, buf_align: std.mem.Alignment, ret_addr: usize) void {
    std.heap.page_allocator.rawFree(buf, buf_align, ret_addr);
}
var count_vtable: std.mem.Allocator.VTable = .{
    .alloc = countAlloc,
    .resize = countResize,
    .remap = countRemap,
    .free = countFree,
};
var count_alloc: std.mem.Allocator = .{ .ptr = &allocs, .vtable = &count_vtable };

pub const ztask_meta = struct {
    pub const ResultType = void;
    pub const ResumeArg = struct {};
};
z_fn vector_actor(v: @Vector(4, u32)) void {
    _ = @yield();
    if (v[0] != 1) @panic("vector parameter lost");
}
pub fn main() !void {
    const vec_align = @alignOf(@Vector(4, u32));
    const task_align = @alignOf(@Task());
    const rt = try @spawn(count_alloc, vector_actor, .{@Vector(4, u32){ 1, 2, 3, 4 }});
    while (rt.state == .yielded) @resume(rt, .{});
    std.debug.print("allocs={d} align={d} task_align={d} vec_align={d}\n", .{
        allocs, last_align, task_align, vec_align,
    });
    if (allocs != 1) return error.AllocOnce;
    if (last_align < task_align) return error.HeadAlignUncovered;
    if (last_align < vec_align) return error.FrameAlignUncovered;
    if (@intFromPtr(rt) % last_align != 0) return error.BaseNotAligned;
    std.debug.print("ok spawn-align-request\n", .{});
}
