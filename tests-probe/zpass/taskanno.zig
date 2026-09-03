// 期望：Sema 通过（*@Task() 标注＋switch 全分支）→ TODO (LLVM)。
const std = @import("std");

z_fn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t: *@Task() = try @spawn(gpa.allocator(), leaf, .{});
    switch (t.state) {
        .running => {},
        .yielded => {},
        .resuming => {},
        .done => {},
        .canceled => {},
    }
}
