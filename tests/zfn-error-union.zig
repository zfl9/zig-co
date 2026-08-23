// z_fn 错误联合返回值 + 跨挂起（async 常见 IO 场景）
//   - 返回 anyerror!u32（显式错误集——frame 合成于声明期需要可布局类型）
//   - 成功路径返回 id*2；错误路径返回 error.TooBig
//   - main 在 @resume 完成后用 if/else 解包 rt.result（错误联合）
const std = @import("std");

z_fn half(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, half, .{4});
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        if (sig == 1) break;
    }
    if (rt.result) |v| {
        if (v != 8) @panic("zfn-error-union: value mismatch");
    } else |_| {
        @panic("zfn-error-union: unexpected error");
    }
}