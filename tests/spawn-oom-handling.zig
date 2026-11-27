const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @spawn OOM -- FailingAllocator returns null after a set count -> error.OutOfMemory rejects gracefully
zfn worker(v: u32) u32 {
    _ = @yield();
    return v;
}

const FailAlloc = struct {
    inner: std.mem.Allocator,
    fail_after: usize,
    count: usize = 0,
    fn alloc(ctx: *anyopaque, len: usize, ptr_align: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        self.count += 1;
        if (self.count > self.fail_after) return null;
        return self.inner.rawAlloc(len, ptr_align, ret_addr);
    }
    fn resize(ctx: *anyopaque, buf: []u8, buf_align: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        return self.inner.rawResize(buf, buf_align, new_len, ret_addr);
    }
    fn remap(ctx: *anyopaque, buf: []u8, buf_align: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        return self.inner.rawRemap(buf, buf_align, new_len, ret_addr);
    }
    fn free(ctx: *anyopaque, buf: []u8, buf_align: std.mem.Alignment, ret_addr: usize) void {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        return self.inner.rawFree(buf, buf_align, ret_addr);
    }
    fn allocator(self: *@This()) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
};

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const inner = gpa.allocator();
    var fa = FailAlloc{ .inner = inner, .fail_after = 0 };
    const fa_alloc = fa.allocator();
    const t = @spawn(fa_alloc, worker, .{@as(u32, 1)}) catch |e| {
        if (e != error.OutOfMemory) return error.WantOOM;
        return;
    };
    _ = t;
    return error.ShouldOOM;
}
