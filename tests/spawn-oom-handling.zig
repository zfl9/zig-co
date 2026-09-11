const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @spawn OOM -- FailingAllocator returns null after a set count -> error.OutOfMemory rejects gracefully
z_fn worker(v: u32) u32 {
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
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const inner = gpa.allocator();
    var fa = FailAlloc{ .inner = inner, .fail_after = 0 };
    const fa_alloc = fa.allocator();
    // Sema owns @spawn's error road (zirZSpawn: the internal alloc is a native try +
    // analyzeRet), so OOM unwinds out of the spawner instead of joining @spawn's own
    // error union. Graceful = clean error return here, no crash, nothing allocated.
    spawnIt(fa_alloc) catch |e| {
        if (e != error.OutOfMemory) return error.WantOOM;
        return;
    };
    return error.ShouldOOM;
}

fn spawnIt(alloc: std.mem.Allocator) !void {
    const r = try @spawn(alloc, worker, .{@as(u32, 1)});
    _ = r;
}
