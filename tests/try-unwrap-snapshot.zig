const std = @import("std");
const Heap = @import("lib/Heap.zig");
// V71 graduated: err union try unwrap (const v = try val) snapshot across a suspend plus the payload
// user-written before the suspend (val = 9) -- snapshot semantics: v = 5 from definition time. History: V69
// once silently produced 9009; V70 rejected it; V71's recognizer arm for .@"try" (inferring from
// the payload) made the spill work.

// V70 closeout graduated: err union try unwrap (`try val`) snapshot across a suspend plus the payload
// user-written before the suspend (val = 9) -- graceful compile-time reject (snapshot violation).
// V69 once silently produced 9009; V70's dep guard took the Full form (transform shapes including .@"try")
// plus user-store reverse tagging (excluding framework write-backs), precisely rejecting genuine
// user writes inside the window.
pub const ZTaskContext = struct {
    pub const Result = E!u32;
    pub const ResumeArg = struct {};
};
const E = error{Oops};

zfn job() E!u32 {
    var val: E!u32 = 5;
    const v = try val;
    val = 9;
    _ = @yield();
    return v * 1000 + try val;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const expected: u32 = 5009;
    const got: u32 = try task.state.done;
    if (got != expected) {
        std.debug.print("FAIL try-unwrap-snapshot: got {d} want 5009\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok try-unwrap-snapshot: {d}\n", .{got});
}
