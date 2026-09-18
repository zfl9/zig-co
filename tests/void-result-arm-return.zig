const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = void;
    pub const ResumeArg = struct {};
};
// A void-returning leaf; the child's result type sets the container's result type here.
z_fn leaf(v: u32) void {
    _ = @yield();
    _ = v;
}
// The station sits in the then-arm while the else-arm only returns. A void result has no
// payload, so the station-less road must leave through done rather than demand a delivery
// constant it cannot have (the acceptance line requires legal programs to compile). Matrix
// case: if-one-arm-return--void, whose site-less section used to trip the gate assertion.
z_fn worker(flag: bool) void {
    if (flag) {
        return z_call leaf(1);
    }
    return {};
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // Drive both roads: the station arm suspends once, the station-less arm finishes at once.
    const with_station = try @spawn(alloc, worker, .{true});
    while (with_station.state == .yielded) @resume(with_station, .{});
    if (with_station.state != .done) return error.WantDone;
    const without_station = try @spawn(alloc, worker, .{false});
    while (without_station.state == .yielded) @resume(without_station, .{});
    if (without_station.state != .done) return error.WantDone;
}
