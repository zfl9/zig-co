// A call result defined outside a loop switch and consumed by its dispatch. The result takes a
// caller-side `.stack` slot (`stack=1`); the dispatch reads it and stores the value into the
// loop-switch slot before re-entering the head, which reloads and dispatches it. The value
// assertion pins that the loop exits with the call's result rather than dispatching the initial
// operand again.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const State = enum { start, done };

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var picks: u32 = 0;

zfn pick() State {
    picks += 1;
    @yield();
    return .done;
}

zfn machine() u32 {
    const v = zcall pick();
    sw: switch (@as(State, .start)) {
        .start => continue :sw v,
        .done => {},
    }
    return picks;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, machine, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) @panic("expected done");
    if (t.state.done != 1) @panic("loop switch dispatch lost the call result");
}
