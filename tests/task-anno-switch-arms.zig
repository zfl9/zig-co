// Expect: Sema passes (*@Task() annotation plus all switch branches) -> TODO (LLVM).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

zfn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t: *@Task() = try @spawn(gpa.allocator(), leaf, .{});
    defer settle_and_free(t, gpa.allocator());
    switch (t.state) {
        .spawning => {},
        .yielded => {},
        .resuming => {},
        .done => {},
        .canceled => {},
    }
}
