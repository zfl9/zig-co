// 【R2 转正】z_fn 内 std.fs 文件写入 + 读回（真实异步程序：日志/持久化）。
// yield 后 createFile/writeAll，main 读回验证内容。

const std = @import("std");

z_fn logger(path: []const u8, msg: []const u8) !void {
    @yield();
    const f = try std.fs.cwd().createFile(path, .{});
    defer f.close();
    try f.writeAll(msg);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, logger, .{ "work/tmp/r2-fs-test.txt", "hello from z_fn\n" });
    while (@resume(rt) != 1) {}
    // 验证文件内容
    const content = try std.fs.cwd().readFileAlloc(gpa, "work/tmp/r2-fs-test.txt", 1024);
    defer gpa.free(content);
    if (!std.mem.eql(u8, content, "hello from z_fn\n")) {
        std.debug.panic("content mismatch: '{s}'", .{content});
    }
    std.debug.print("ok: fs write + read\n", .{});
}
