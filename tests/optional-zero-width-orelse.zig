// `orelse` over optionals whose payload is zero-width but not `void` (`u0`, an empty struct,
// a one-variant enum and a one-variant tagged union) still joins a value-carrying block parameter.
// The non-null arm carries `optional_payload(T, ...)`; it must type-match the zero-width join label
// and pass the lowering branch-argument check on both the null and non-null arms.
const Heap = @import("lib/Heap.zig");

const Empty = struct {};
const OneEnum = enum { only };
const OneUnion = union(enum) { only: void };

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

fn maybe_u0(want_null: bool) ?u0 {
    if (want_null) return null;
    return 0;
}

fn maybe_empty(want_null: bool) ?Empty {
    if (want_null) return null;
    return .{};
}

fn maybe_enum(want_null: bool) ?OneEnum {
    if (want_null) return null;
    return .only;
}

fn maybe_union(want_null: bool) ?OneUnion {
    if (want_null) return null;
    return .{ .only = {} };
}

fn mark_u0(fell_back: *u32) u0 {
    fell_back.* += 1;
    return 0;
}

fn mark_empty(fell_back: *u32) Empty {
    fell_back.* += 1;
    return .{};
}

fn mark_enum(fell_back: *u32) OneEnum {
    fell_back.* += 1;
    return .only;
}

fn mark_union(fell_back: *u32) OneUnion {
    fell_back.* += 1;
    return .{ .only = {} };
}

zfn worker(want_null: bool) u32 {
    @yield();
    var fell_back: u32 = 0;
    const a = maybe_u0(want_null);
    const av = a orelse mark_u0(&fell_back);
    _ = av;
    const b = maybe_empty(want_null);
    const bv = b orelse mark_empty(&fell_back);
    _ = bv;
    const c = maybe_enum(want_null);
    const cv = c orelse mark_enum(&fell_back);
    _ = cv;
    const d = maybe_union(want_null);
    const dv = d orelse mark_union(&fell_back);
    _ = dv;
    return fell_back;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const null_task = try @spawn(alloc, worker, .{true});
    defer null_task.free(alloc);
    while (null_task.state == .yielded) @resume(null_task, {});
    switch (null_task.state) {
        .done => |v| if (v != 4) return error.NullFallbackMismatch,
        else => return error.NotDone,
    }

    const value_task = try @spawn(alloc, worker, .{false});
    defer value_task.free(alloc);
    while (value_task.state == .yielded) @resume(value_task, {});
    switch (value_task.state) {
        .done => |v| if (v != 0) return error.ValueFallbackMismatch,
        else => return error.NotDone,
    }
}
