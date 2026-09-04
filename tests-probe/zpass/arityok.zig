// 期望：Sema 通过（arity 正确）→ TODO (LLVM)（compositor 非 leaf，L2a 只展 leaf，正确跳过）。
const std = @import("std");

z_fn leaf(a: u32) void {
    _ = a;
    @yield();
}

z_fn comp() void {
    z_call leaf(41);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
