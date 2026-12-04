const std = @import("std");
const builtin = @import("builtin");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct { inc: u32 = 1 };
};

var task_storage: [16384]u8 align(16) = undefined;

fn sum_ordinary(a: u32, b: u32) u32 {
    return a * 3 + b;
}

zfn worker(limit: u32) u32 {
    // The pass has to lower a builtin whose only reference slot is vacant: Sema emits
    // `wasm_memory_size` with `operand = .none`, so the walk reads the slot and finds nothing.
    // 7 is not the result `main` expects, so a wrong memory size fails the run instead of
    // coinciding with the expected value.
    if (comptime builtin.cpu.arch.isWasm()) {
        if (@wasmMemorySize(0) == 0) return 7;
    }
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < limit) : (i += 1) {
        const event = @yield();
        acc += 1 + event.inc;
    }
    return acc;
}

pub fn main() u8 {
    var fba = std.heap.FixedBufferAllocator.init(&task_storage);
    const alloc = fba.allocator();
    const task = @spawn(alloc, worker, .{3}) catch return 2;
    while (task.state == .yielded) @resume(task, .{ .inc = 2 });
    const got = switch (task.state) {
        .done => |value| value,
        else => return 3,
    };
    return if (got == 9 and sum_ordinary(2, 3) == 9) 0 else 1;
}
