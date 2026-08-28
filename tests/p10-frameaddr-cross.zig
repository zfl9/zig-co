// 【tests-bug】@frameAddress() 跨挂起 → 编译器 panic（reached unreachable code）。
// 症状: `const a = @frameAddress(); @yield(); _ = a;` 编译期 SIGABRT。帧地址
//       与 z_fn 帧提升机制直接交互（任务帧在堆上，重入后地址应稳定）→
//       Sema 期帧类型合成或 Air 路径未预期 frame_addr。下一步：抓栈定位。
// 期望终态: 正常 1（或语义化设计：文档说明帧地址语义）。
const std = @import("std");
// 探针：@frameAddress() 跨挂起——z_fn 帧在堆上提升，重放后地址应稳定。
// 期望：正常 1。
z_fn job() u32 {
    var a: usize = @frameAddress();
    @yield();
    _ = &a; // 取址抑制 never-mutated lint（地址跨段读取）
    if (a == 0) return 2;
    return 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 1) {
        std.debug.print("FAIL p10-frameaddr-cross: got {d} want 1\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p10-frameaddr-cross: {d}\n", .{got});
}
