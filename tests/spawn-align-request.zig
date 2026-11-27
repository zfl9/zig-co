const std = @import("std");
// [allocation alignment] One allocation holds the task head and the frame trailing it, so
// `@spawn` has to request the alignment of both halves. A counting allocator records what the pass
// asked for: the request must always cover `@alignOf(@Task())`, and it must cover the frame when a
// vector parameter makes the frame ask for more than the head does (a vector parameter lives in the
// frame). Before this change the helper called `alloc(u8, n)`, which promises byte alignment only,
// while the pass reached the head through a `*Task` claiming the task's natural alignment, and the
// address itself had to satisfy that claim.
// [frame offset] Aligning the base is only half of it: the frame sits at `task + frame_start`,
// so the frame's own alignment holds only if that offset is a multiple of it. Nobody stores the
// offset anymore: `@spawn` writes the allocation alignment into the head, and every side derives
// `alignForward(@sizeOf(@Task()), alloc_align)` from it (`@resume`/`@cancel` hold the task pointer
// without the frame type). The assertions below pin the derivation: the stored alignment must
// equal what the allocator was asked for, the derived offset must be padded, and a frame slot
// must actually land on its natural alignment at run time.
// [allocation size] The head also records the size of the whole allocation, because Zig's `free`
// takes the length while a task outlives the scope that spawned it. The counting allocator is the
// evidence: the recorded field must equal exactly what the allocator was asked for, and it can never
// be smaller than the frame offset that lives inside the same allocation.
var allocs: usize = 0;
var last_align: usize = 0;
var last_len: usize = 0;
var slot_misaligned: bool = false;
fn countAlloc(_: *anyopaque, len: usize, ptr_align: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
    allocs += 1;
    last_align = ptr_align.toByteUnits();
    last_len = len;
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

pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};
zfn vector_worker(v: @Vector(4, u32)) void {
    // A local that lives across the suspension: its slot is what the offset has to align.
    var local: @Vector(4, u32) = v;
    @yield();
    if (v[0] != 1) @panic("vector parameter lost");
    if (@intFromPtr(&local) % @alignOf(@Vector(4, u32)) != 0) slot_misaligned = true;
    if (local[0] != 1) @panic("vector local lost");
}
pub fn main() !void {
    const vec_align = @alignOf(@Vector(4, u32));
    const head_align = @alignOf(@Task());
    const task = try @spawn(count_alloc, vector_worker, .{@Vector(4, u32){ 1, 2, 3, 4 }});
    defer task.free(count_alloc);
    while (task.state == .yielded) @resume(task, {});
    const frame_start = std.mem.alignForward(usize, @sizeOf(@Task()), @as(usize, task.alloc_align));
    std.debug.print("allocs={d} align={d} head_align={d} vec_align={d} alloc_align={d} " ++
        "frame_start={d} alloc_size={d} head={d}\n", .{
        allocs, last_align, head_align, vec_align, task.alloc_align, frame_start, task.alloc_size, @sizeOf(@Task()),
    });
    if (allocs != 1) return error.AllocOnce;
    if (last_align < head_align) return error.HeadAlignUncovered;
    if (last_align < vec_align) return error.FrameAlignUncovered;
    if (@intFromPtr(task) % last_align != 0) return error.BaseNotAligned;
    if (last_align != task.alloc_align) return error.StoredAlignMismatch;
    if (!std.math.isPowerOfTwo(task.alloc_align)) return error.AlignNotPowerOfTwo;
    if (frame_start < @sizeOf(@Task())) return error.FrameOffsetInsideHead;
    if (frame_start % vec_align != 0) return error.FrameOffsetMisaligned;
    if (task.alloc_size != last_len) return error.AllocSizeMismatch;
    if (task.alloc_size < frame_start) return error.AllocSizeBelowFrameOffset;
    if (slot_misaligned) return error.FrameSlotMisaligned;
    std.debug.print("ok spawn-align-request\n", .{});
}
