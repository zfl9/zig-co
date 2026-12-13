const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;

    pub fn on_finish(self: *@This(), task: *@Task()) void {
        _ = self;
        finish_calls += 1;
        // The terminal tail commits `.done` before the hook runs, so the hook must see the
        // delivered payload, not the transient `.spawning` state.
        switch (task.state) {
            .done => |result| {
                if (result != expected) @panic("hook saw the wrong result");
                hook_saw_done = true;
            },
            else => @panic("hook ran before .done was committed"),
        }
    }
};

const expected: u32 = 7;
const off = false;

var finish_calls: u32 = 0;
var hook_saw_done: bool = false;

// The only suspension-shaped source element is pruned by Sema, so the AIR has no suspend point.
// The spawn's first drive therefore reaches the return and runs the terminal tail -- on_finish
// included -- synchronously before @spawn hands the task back.
zfn quick() u32 {
    if (off) {
        @yield();
    }
    return expected;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, quick, .{});
    defer t.free(alloc);
    if (t.state != .done) return error.WantDoneAtSpawn;
    if (t.state.done != expected) return error.WantSeven;
    // Read after @spawn returned: the hook has already run on this very drive.
    if (finish_calls != 1) return error.HookNotSynchronous;
    if (!hook_saw_done) return error.HookSawWrongState;
}
