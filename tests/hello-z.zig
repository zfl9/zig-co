// hello_z: z 家族原语端到端示例
//   z_fn    = 可挂起函数(actor 化, 零动态分配)
//   z_yield = 挂起点(一期: 仅限函数体顶层, 不可在循环/分支内)
//   z_call  = 嵌套调用(子帧内嵌父帧 children 槽, 级联挂起/恢复)
//   z_spawn = 根创建(执行到首个挂起点, 返回帧值)
//   @zResume = 恢复帧(返回 u8 信号: 0=再次挂起, 1=完成)
const std = @import("std");

z_fn worker(id: u32, times: u32) u32 {
    @yield(); // 挂起点 1(表达式返回 Event)
    @yield(); // 挂起点 2
    if (times == 0) return 0; // 参数照常使用(一期: 无循环挂起)
    return id * times;
}

z_fn driver() u32 {
    const total = z_call worker(3, 4); // 嵌套: 子帧在父帧 children 槽
    return total + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, driver, .{}); // 执行到首个挂起点(worker 的 z_yield #1)
    var resumes: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        resumes += 1;
        if (sig == 1) break;
    }
    if (rt.result != 13) @panic("value mismatch");
}
