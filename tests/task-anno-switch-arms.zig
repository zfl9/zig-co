// Expect: Sema passes (*@Task() annotation plus all switch branches) -> TODO (LLVM).
const std = @import("std");

z_fn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t: *@Task() = try @spawn(gpa.allocator(), leaf, .{});
    switch (t.state) {
        .spawning => {},
        .yielded => {},
        .resuming => {},
        .done => {},
        .canceled => {},
    }
}
