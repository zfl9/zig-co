// A `?void` `orelse` joins a void block parameter whose non-null arm carries an
// `optional_payload(void, ...)` instruction rather than `.void_value`; the lowering pass must
// canonicalize that void branch argument before emitting the `z_br`. The test pins both the
// `zcall` shape that hit the ICE and the same `orelse` over an ordinary call in a zfn, exercising
// the null and non-null arms at runtime.
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = enum { make_null, make_value };
};

var foo_calls: u32 = 0;

fn foo() void {
    foo_calls += 1;
}

fn ordinary_leaf(want_null: bool) ?void {
    if (want_null) return null;
    return {};
}

zfn leaf() ?void {
    switch (@yield()) {
        .make_null => return null,
        .make_value => return {},
    }
}

zfn worker(ordinary_null: bool) void {
    const first = zcall leaf();
    first orelse foo();
    const second = zcall leaf();
    second orelse foo();
    const ordinary_a = ordinary_leaf(ordinary_null);
    ordinary_a orelse foo();
    const ordinary_b = ordinary_leaf(!ordinary_null);
    ordinary_b orelse foo();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{true});
    defer task.free(alloc);
    var resumes: u32 = 0;
    while (task.state == .yielded) {
        const arg: ZContext.ResumeArg = if (resumes == 0) .make_null else .make_value;
        @resume(task, arg);
        resumes += 1;
    }
    if (resumes != 2) return error.WrongResumeCount;
    switch (task.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (foo_calls != 2) return error.WrongFooCalls;
}
