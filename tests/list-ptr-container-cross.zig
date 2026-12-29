const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = void;
};
// Container pointer parameter (main's ArrayList; the zfn appends and reads across
// a suspend). Sibling of ptr-param-family-cross (u32 half); this half carries its own
// error-union Result.
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-error-set-fs-write.zig).
zfn list_ptr(alloc: std.mem.Allocator, list: *std.ArrayList(u32)) error{OutOfMemory}!u32 {
    @yield();
    try list.append(alloc, 42);
    var total: u32 = 0;
    for (list.items) |v| total += v;
    return total;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(alloc);
    try list.append(alloc, 10);
    try list.append(alloc, 20);
    const t = try @spawn(alloc, list_ptr, .{ alloc, &list });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    const v: u32 = try t.state.done;
    // 10+20+42 = 72
    if (v != 72) return error.ListPtrWant72;
    if (list.items.len != 3) return error.ListLenWant3;
}
