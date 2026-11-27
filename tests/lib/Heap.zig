//! Leak-checked heap for the corpus.
//!
//! The matrix compiles a case with `build-exe` and runs the binary (`work/run.sh`), so
//! `std.testing.allocator` is out of reach: its leak check belongs to the test runner, which reads
//! `allocator_instance.deinit()` after the test body. The allocator underneath is the same one --
//! `std.testing.allocator` is a `GeneralPurposeAllocator` (`DebugAllocator`) whose config enables
//! safety, stack traces and a canary -- so a case can ask the same question itself. A leak prints
//! its allocation site(s) as the check runs and then fails the case at exit, instead of being
//! reclaimed silently when the process ends.
//!
//! Usage: the heap goes first so its `deinit` runs after every task handle's own `defer` (defers
//! run last-in, first-out). Task cleanup is a separate concern: use `lib/task.zig` when a handle
//! needs to be settled before it is freed.
//!
//! ```zig
//! var heap: Heap = .{};
//! defer heap.deinit();
//! const alloc = heap.allocator();
//! const task = try @spawn(alloc, worker, .{});
//! defer task.free(alloc);
//! ```

const std = @import("std");

const Heap = @This();

/// The fields `std.testing.allocator` uses, minus its canary (that marker exists to catch a
/// `DebugAllocator` passed where the testing allocator is expected, which cannot happen here).
gpa: std.heap.DebugAllocator(.{
    .stack_trace_frames = if (std.debug.sys_can_stack_trace) 10 else 0,
    .resize_stack_traces = true,
}) = .init,

pub fn allocator(self: *Heap) std.mem.Allocator {
    return self.gpa.allocator();
}

/// Release the heap and fail the case when a block outlived it. The debug allocator logs every
/// leak with its allocation stack trace before answering `.leak`, so the panic message is the
/// verdict and the log above it is the evidence.
pub fn deinit(self: *Heap) void {
    switch (self.gpa.deinit()) {
        .ok => {},
        .leak => @panic("leak: the case still owns memory at exit (allocation site(s) logged above)"),
    }
}
