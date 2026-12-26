// A `zcall` site marked as an inline candidate inlines its callee's body: the child frame, the
// parameter copies and the call disappear, and the callee's suspension points become the caller's.
// The current shape criterion is a pure tail site; this case pins the authorized shapes and the
// values they produce: a leaf callee, a chain of inline wrappers, a call with a `defer` in an
// already-exited block, a `const` alias with nothing between the site and the return, a return that
// stands inside an `if` arm with nothing after it, and the three UserRet forms (error union, large
// aggregate, void). The `zfn-inline` gate reads the pre-optimization IR and asserts that each
// inlined wrapper no longer calls its callee, while the sixteen denied shapes still do.
//
// The denied shapes are here for the other direction: an identity `@as` around the site, a
// post-processed result (`+ 0`, field access, `try`, `catch`, `orelse`), a `const` alias whose tail
// still runs caller code (from the function body or from an `if` arm), a `defer`/`errdefer`
// declared after the site, a `noinline` callee, a live plain `defer`, a live `errdefer`, a return
// type that differs from the callee's UserRet, and the two inferred-error-set owners (callee and
// caller) must stay on the ordinary path. None is a diagnostic; they simply do not inline.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Big = struct {
    a: u32,
    b: u32,
    c: u32,
    d: u32,
};

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var exited_defer_ran: u32 = 0;
var live_defer_ran: u32 = 0;
var errdefer_ran: bool = false;
var alias_observed: u32 = 0;
var tail_defer_ran: u32 = 0;
var tail_errdefer_ran: u32 = 0;

zfn leaf(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn leaf_wrapper(v: u32) u32 {
    return zcall leaf(v);
}

// Denied: the identity `@as` is folded by Sema, but at the source level the return's operand is
// the coercion node, not the site. The predicate is syntactic on purpose: it does not reason
// about whether a given coercion is the identity, so a caller written this way keeps the call.
zfn coerced_site(v: u32) u32 {
    return @as(u32, zcall leaf(v));
}

// Denied: the alias keeps `return r`'s operand equal to the site ref, but a caller-authored store
// still stands between the site and the return. Inlining would delete the site's cancel guard and
// let that store run on the cancel path (`zfn-inline-cancel` pins the canceled outcome); the
// emitted-interval scan is what rejects the shape.
zfn alias_tail_observed(v: u32) u32 {
    const r = zcall leaf(v);
    alias_observed = r;
    return r;
}

var arm_observed: u32 = 0;
// Denied: the same alias, but the `return` stands inside an `if` arm, so the caller-authored store
// between the site and the return lives in a block rather than in the function body's own statement
// list. The rule is about the emitted interval, not about which scope wrote it, so a position taken
// from the arm must still show the store -- the interval is read over the instruction list the
// compiler only ever appends to, never over a body list whose indices a later block unwind could
// reinterpret. The `unreachable` after the `if` is what this shape needs to compile: it is the
// last instruction of the body, so the arm's `return` stays the body's last recorded one.
zfn alias_arm(v: u32) u32 {
    if (v > 0) {
        const r = zcall leaf(v);
        arm_observed = r;
        return r;
    }
    unreachable;
}

// Denied: a `defer` declared after the site. The `defer` statement emits nothing into the enclosing
// body's instruction list -- its body is spliced into `astgen.extra` as a range -- so a scan of that
// list would see an empty tail. The body's own instructions are emitted into the instruction list
// the scan does read, which is why the shape is refused. Inlining would delete the site's cancel
// guard, and the canceled path in `zfn-inline-cancel` pins that this defer must not run there.
zfn alias_defer_tail(v: u32) u32 {
    const r = zcall leaf(v);
    defer tail_defer_ran +%= 1;
    return r;
}

// Denied: the same shape with `errdefer`. The error path never runs, but the body's instructions are
// emitted where the interval reads them, so the shape is refused for the same reason.
zfn alias_errdefer_tail(v: u32) u32 {
    const r = zcall leaf(v);
    errdefer tail_errdefer_ran +%= 1;
    return r;
}

// Denied: the site is followed by an arithmetic operation. The return's operand is the addition,
// not the raw call ref; inlining would have to splice the callee before the addition, which is not
// the current inline-candidate shape.
zfn add_zero(v: u32) u32 {
    return zcall leaf(v) + 0;
}

// Denied: field access is a post-processing operation. The return's operand is the field value,
// not the call ref.
zfn field_site(v: u32) u32 {
    return (zcall big_leaf(v)).a;
}

// Denied: the callee carries `noinline`. Inlining is a source-level rewrite of the caller, but
// honoring the callee's directive is the point of the boundary; the site stays a call.
noinline zfn noinline_leaf(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn noinline_wrapper(v: u32) u32 {
    return zcall noinline_leaf(v);
}

zfn mid(v: u32) u32 {
    return zcall leaf(v + 1);
}

zfn top(v: u32) u32 {
    return zcall mid(v + 1);
}

// Authorized: a `const` alias with nothing between the site and the return. The `const` emits only
// `validate_const` and a debug record, so the site is still the body's only caller-authored
// instruction after the synchronous prefix, and the emitted-interval scan accepts it.
zfn alias_tail(v: u32) u32 {
    const r = zcall leaf(v);
    return r;
}

// Authorized: the site's `return` stands inside an `if` arm. The criterion is the emitted interval,
// not where the `return` sits in the function body, so a nested tail with nothing after the site is
// the same shape as a top-level one -- the cancel cut has nothing to skip either way. The
// `unreachable` is what the shape needs to compile: it is the body's last instruction, so the arm's
// `return` stays the body's last recorded one. `alias_arm` is the denied counterpart, one store in
// the same arm.
zfn arm_tail(v: u32) u32 {
    if (v > 0) return zcall leaf(v);
    unreachable;
}

zfn exited_defer(v: u32) u32 {
    {
        // The block exits before the site, so this defer is not in the site's live set and must not
        // block the inline. It still runs at the block's own exit.
        defer exited_defer_ran += 1;
    }
    return zcall leaf(v);
}

// Denied: the plain defer is live at the site. The callee's body must not move inside the defer's
// scope; the ordinary path keeps the defer on the caller's block exit.
zfn live_defer(v: u32) u32 {
    defer live_defer_ran += 1;
    return zcall leaf(v);
}

zfn eu_leaf(v: u32) error{OOM}!u32 {
    @yield();
    if (v == 0) return error.OOM;
    return v + 1;
}

zfn eu_wrapper(v: u32) error{OOM}!u32 {
    return zcall eu_leaf(v);
}

zfn opt_leaf(v: u32) ?u32 {
    @yield();
    if (v == 0) return null;
    return v + 1;
}

// Denied: `try` inserts an error check and an error-path return after the site. The outer return's
// operand is the try block, not the call ref; AstGen also records the error-path return with a null
// operand, so the site cannot be the body's final ret operand either.
zfn try_site(v: u32) error{OOM}!u32 {
    return try zcall eu_leaf(v);
}

// Denied: `catch` wraps the site in a block; the return's operand is the block result.
zfn catch_site(v: u32) u32 {
    return zcall eu_leaf(v) catch 0;
}

// Denied: `orelse` is the optional analogue of `catch`; the return's operand is the block result.
zfn orelse_site(v: u32) u32 {
    return zcall opt_leaf(v) orelse 0;
}

const Holder = struct {
    base: u32,

    zfn add(self: Holder, v: u32) u32 {
        @yield();
        return self.base + v;
    }
};

zfn method_wrapper(h: Holder, v: u32) u32 {
    return zcall h.add(v);
}

zfn generic_leaf(comptime T: type, v: T) T {
    @yield();
    return v;
}

zfn generic_wrapper(v: u32) u32 {
    return zcall generic_leaf(u32, v);
}

zfn big_leaf(v: u32) Big {
    @yield();
    return .{ .a = v, .b = v + 1, .c = v + 2, .d = v + 3 };
}

zfn big_wrapper(v: u32) Big {
    return zcall big_leaf(v);
}

zfn void_leaf(v: u32) void {
    @yield();
    _ = v;
}

zfn void_wrapper(v: u32) void {
    return zcall void_leaf(v);
}

// Denied: the errdefer is live at the site. The callee's UserRet matches, so this is exactly the
// site shape where a live errdefer makes the cancel cleanup carry runtime instructions; the
// current inline criterion still requires the site's live defer set (plain and error) to be
// empty, and inlining would delete the site's guard/cleanup host.
zfn live_errdefer(v: u32) error{OOM}!u32 {
    errdefer errdefer_ran = true;
    return zcall eu_leaf(v);
}

// Denied: the callee's inferred error set is per function, and the inline path cannot own its
// resolution.
zfn ies_leaf(v: u32) !u32 {
    @yield();
    if (v == 0) return error.IES;
    return v + 1;
}

zfn ies_wrapper(v: u32) !u32 {
    return zcall ies_leaf(v);
}

// Denied: the caller itself has an active inferred error set, so the inlined body would analyze
// under the caller's set ownership.
zfn ies_caller(v: u32) !u32 {
    return zcall eu_leaf(v);
}

// Denied: `error{OOM}!u32` widens to `anyerror!u32` at the wrapper's return. Inlining would make
// the site stop being the return's operand, so the type identity is a precondition, not a
// convenience.
zfn widening_leaf(v: u32) error{OOM}!u32 {
    @yield();
    return v + 1;
}

zfn widening_wrapper(v: u32) anyerror!u32 {
    return zcall widening_leaf(v);
}

zfn run(v: u32) u32 {
    const a = zcall leaf_wrapper(v);
    const b = zcall top(v);
    const c = zcall exited_defer(v);
    const d = zcall eu_wrapper(v) catch 0;
    const d_err = zcall eu_wrapper(0) catch 0;
    const e = zcall big_wrapper(v);
    const l = zcall live_defer(v);
    const f = zcall live_errdefer(v) catch 0;
    const g = zcall widening_wrapper(v) catch 0;
    const m = zcall ies_wrapper(v) catch 0;
    const n = zcall ies_caller(v) catch 0;
    const h = zcall generic_wrapper(v);
    const i = zcall coerced_site(v);
    const j = zcall noinline_wrapper(v);
    const k = zcall method_wrapper(.{ .base = v }, v);
    const o = zcall add_zero(v);
    const p = zcall field_site(v);
    const q = zcall try_site(v) catch 0;
    const r = zcall catch_site(v);
    const s = zcall orelse_site(v);
    const t = zcall alias_tail(v);
    const u = zcall alias_tail_observed(v);
    const w = zcall alias_arm(v);
    const x = zcall alias_defer_tail(v);
    const y = zcall alias_errdefer_tail(v);
    const z = zcall arm_tail(v);
    zcall void_wrapper(v);
    return a + b + c + d + d_err + e.a + e.b + e.c + e.d + l + f + g + m + n + h + i + j + k +
        o + p + q + r + s + t + u + w + x + y + z;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const task = try @spawn(alloc, run, .{10});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != 319) return error.Want319,
        else => return error.WantDone,
    }
    if (exited_defer_ran != 1) return error.ExitedDeferMustRun;
    if (live_defer_ran != 1) return error.LiveDeferMustRun;
    if (errdefer_ran) return error.ErrdeferMustNotRun;
    if (alias_observed != 11) return error.AliasObserved;
    if (arm_observed != 11) return error.ArmObserved;
    if (tail_defer_ran != 1) return error.TailDeferMustRun;
    if (tail_errdefer_ran != 0) return error.TailErrdeferMustNotRun;
}
