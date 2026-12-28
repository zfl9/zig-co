// `resume` and `suspend` are ordinary identifiers after leaving Token.keywords; `nosuspend`
// remains the no-op keyword and `@resume` remains the task builtin. The test also drives a real
// task so the builtin path stays covered next to the identifier spellings.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Values = struct {
    const resume = 10;
    const suspend = 20;
};

const Action = enum { resume, suspend };
const Pair = struct { resume: u32, suspend: u32 };

const Functions = struct {
    fn suspend(resume: u32) u32 {
        return resume + 5;
    }
};

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker() u32 {
    @yield();
    return 7;
}

pub fn main() !void {
    const resume = Values.resume;
    const suspend = Values.suspend;
    const pair: Pair = .{ .resume = resume, .suspend = suspend };
    if (pair.resume != 10 or pair.suspend != 20) return error.IdentifierField;
    if (Functions.suspend(resume) != 15) return error.IdentifierFunction;

    var action: Action = .resume;
    nosuspend {
        action = .suspend;
    }
    if (action != .suspend) return error.NosuspendChanged;

    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != 7) return error.ResumeValue,
        else => return error.NotDone,
    }
}
