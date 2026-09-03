// 期望：Sema 通过（arity 正确）→ TODO (LLVM): z_call marker reached codegen。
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
