// tests/lib/epoll.zig -- a mock epoll event-loop scheduler (test library).
//
// Mirrors a real epoll event loop:
//   1. One z_fn task (handler) per connection, suspending once per stage (read -> process -> write).
//   2. The ready table (ReadySpec) = the kernel event arrival schedule (which round each fd fires on).
//   3. pollTasks() = epoll_wait + dispatch: scan the ready table each round,
//      and @resume every "ready but incomplete" connection (advancing its handler one stage).
//   4. cancelPending() = timeout eviction (cooperative @cancel).
//   5. shutdownAll() = graceful shutdown (bulk cancel, then resume each task to completion).
//
// Note: a real epoll @resume(rt, event) payload belongs to the F1 event system (unimplemented);
// the ready table only decides "when to resume", and Event emulates event-type dispatch in tests.
// This library is plain ordinary code (no z_fn); all z primitives operate through the generic frame type T.

const std = @import("std");

/// Mock kernel event kind (marker only for now: @resume carries no event payload yet).
pub const Event = enum(u8) {
    readable,
    writable,
    timer,
    shutdown,

    pub fn label(self: Event) []const u8 {
        return switch (self) {
            .readable => "R",
            .writable => "W",
            .timer => "T",
            .shutdown => "S",
        };
    }
};

/// Ready-table entry: fd (= index into tasks) fires event on round (1-based).
pub const ReadySpec = struct {
    fd: u32,
    round: u32,
    event: Event,
};

fn isReady(ready: []const ReadySpec, fd: u32, round: u32) bool {
    // Event already arrived (scheduled round <= current clock) -> connection ready to run.
    for (ready) |rs| {
        if (rs.fd == fd and rs.round <= round) return true;
    }
    return false;
}

/// Poll driver (epoll_wait + dispatch loop):
/// Resume each "ready but incomplete" task once per round (run-to-next-suspend).
/// Return the total dispatch round count (including the final all-done round; 1-based).
pub fn pollTasks(
    comptime T: type,
    tasks: []const T,
    sigs: []u8,
    ready: []const ReadySpec,
    max_round: u32,
) u32 {
    var round: u32 = 0;
    while (true) {
        round += 1; // Tick the round clock.
        var pending = false;
        for (tasks, 0..) |t, i| {
            if (sigs[i] == 1) continue;
            pending = true;
            if (!isReady(ready, @intCast(i), round)) continue; // Event not arrived yet; keep waiting.
            sigs[i] = @resume(t);
        }
        if (!pending) break;
        if (round >= max_round) break;
    }
    return round;
}

/// Evict timed-out tasks: cooperatively @cancel every incomplete task.
/// A canceled task sees it at the next suspend point or returns early on z_call completion path (signal 1).
pub fn cancelPending(comptime T: type, tasks: []const T, sigs: []u8) usize {
    var n: usize = 0;
    for (tasks, 0..) |t, i| {
        if (sigs[i] != 1) {
            @cancel(t);
            n += 1;
        }
    }
    return n;
}

/// Shut down gracefully: cancel all suspended tasks, then resume each one to completion.
/// Return the completion count (should equal tasks.len).
pub fn shutdownAll(comptime T: type, tasks: []const T, sigs: []u8) usize {
    _ = cancelPending(T, tasks, sigs);
    var done: usize = 0;
    for (tasks, 0..) |t, i| {
        var guard: u32 = 0;
        while (sigs[i] != 1) : (guard += 1) {
            if (guard > 64) @panic("shutdownAll: stuck task");
            sigs[i] = @resume(t);
        }
        done += 1;
    }
    return done;
}