// Expect: Sema passes (*@Task() annotation plus all switch branches) -> TODO (LLVM).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

zfn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t: *@Task() = try @spawn(gpa.allocator(), leaf, .{});
    defer t.free(gpa.allocator());
    switch (t.state) {
        .spawning => {},
        .yielded => {},
        .resuming => {},
        .done => {},
        .canceled => {},
    }
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
}
