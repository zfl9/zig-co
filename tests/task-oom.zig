const std = @import("std");
// The @spawn OOM path: allocator.alloc returns null -> try @spawn becomes error.OutOfMemory
var null_ctx: u8 = 0;
fn failAlloc(_: *anyopaque, _: usize, _: std.mem.Alignment, _: usize) ?[*]u8 {
    return null;
}
fn failResize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
    return false;
}
fn failRemap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
    return null;
}
fn failFree(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize) void {}
var failing_vtable: std.mem.Allocator.VTable = .{
    .alloc = failAlloc,
    .resize = failResize,
    .remap = failRemap,
    .free = failFree,
};
var failing_alloc: std.mem.Allocator = .{ .ptr = &null_ctx, .vtable = &failing_vtable };

pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn counter() u32 {
    _ = @yield();
    return 7;
}
pub fn main() !void {
    // Sema owns @spawn's error road (zirZSpawn: the internal alloc is a native try +
    // analyzeRet), so OOM unwinds out of the spawner instead of joining @spawn's own
    // error union. Graceful = clean error return here, no crash, nothing allocated.
    spawnIt(failing_alloc) catch |e| {
        std.debug.print("oom: {s}\n", .{@errorName(e)});
        if (e != error.OutOfMemory) return error.WantOOM;
        return;
    };
    return error.ShouldOOM;
}

fn spawnIt(alloc: std.mem.Allocator) !void {
    const r = try @spawn(alloc, counter, .{});
    _ = r;
}