//! z-pass lowering pass.
//!
//! Responsibility: Sema emits only markers (z_call/z_spawn/z_yield/z_resume/z_cancel/z_task);
//! frame layout and AIR rewriting are fully self-closed inside this pass, finally producing
//! AIR that codegen can consume directly.
//!
//! Hook point: end of `PerThread.analyzeFnBodyInner` (Sema alive, AIR finalized, Liveness not started).
//! Ordering contract: the pass runs before Liveness/Legalize/all backends and must
//! unconditionally expand every marker.
// Navigation map (file order; section banners mark each part; banners are
// comment-only, code never moves for them):
//   Part 1: file header (the doc comment above) + this map.
//   Part 2: AIR reader helpers (airViewOf/tagOf/dataOf/...).
//   Part 3: frame/task routing (BaseRefs/routeTopInst/seg*).
//   Part 4: todo + leaf narrow gate.
//   Part 5: plant materials + loop recognizers (ZLoopSite/...).
//   Part 6: switch recognizers + rewrite (ZSwitchSite/...).
//   Part 7: plant resume-head/merge-load emitters.
//   Part 8: lowerLeaf (leaf lowering).
//   Part 9: comp small helpers (compChildCall/maxUnionTy/...).
//   Part 10: early-exit family (ZEarlyExit/earlyRetOf/catchOf/...).
//   Part 11: PlantCtx session carrier + emitSegFlow.
//   Part 12: comp lowering (lowerCompLoop/Switch/LoopBodyFast).
//   Part 13: survey types + plantSurveyShape.
//   Part 14: plant assembly (Prepare/Front/Flat/Else) + lowerCompPlant/Compositor.
//   Part 15: RefWalker (operand find/replace/verify).
//   Part 16: assert self-verification family.
//   Part 17: drive/expand/spawn/marker machinery.
//   Part 18: LowerWriter + emission helpers.
const std = @import("std");
const Air = @import("Air.zig");

// Layout pin: the ~60 @ptrCast sites in this file reinterpret between u32 (AIR extra
// storage) and Index/Ref. Both enums are u32-tagged (4 bytes, align 4) by construction;
// this pins that assumption at compile time so a future tag-type change fails loudly
// here instead of silently corrupting extra traffic.
comptime {
    std.debug.assert(@sizeOf(Air.Inst.Index) == 4);
    std.debug.assert(@sizeOf(Air.Inst.Ref) == 4);
}
const InternPool = @import("InternPool.zig");
const Sema = @import("Sema.zig");
const Type = @import("Type.zig");
const Zcu = @import("Zcu.zig");

const log = std.log.scoped(.z_lower);

/// One lowering record per analyzed function (skeleton: marker census;
/// layout fields accrue as leaf slices land).
pub const ZFnRecord = struct {
    is_z_fn: bool,
    z_call_count: u32 = 0,
    z_spawn_count: u32 = 0,
    z_yield_count: u32 = 0,
    z_resume_count: u32 = 0,
    z_cancel_count: u32 = 0,
    z_task_count: u32 = 0,
    /// Lowered (leaf dispatch landed; codegen must not see markers again).
    lowered_leaf: bool = false,
    /// Lowered (pure-forwarding compositor dual-block landed).
    lowered_comp: bool = false,
};

/// z-pass hidden parameter count (task/frame/result), read from the producer's definition in
/// AstGen so the compiler's copies cannot drift.
/// Untyped (comptime_int): fits both u32 and usize contexts, avoiding @as/@intCast
/// (pinning :usize would only move conversions to u32 sites, needing heavier @intCast).
const z_hidden_param_count = std.zig.AstGen.z_hidden_param_count;

/// z-pass layout constants: Task = lib/std/ztask.zig Task{ meta:0, canceling:1, state:2 },
/// frame tuple = { pc:0, params.., spills.. } (param/spill slots always derive as 1+idx,
/// no separate constants). Keep in sync when changing Task field order or frame layout.
const z_task_field_canceling: u32 = 1;
const z_task_field_state: u32 = 2;
const z_task_field_entry: u32 = 3;
const z_frame_field_pc: u32 = 0;

/// ActorRet = enum{ yielded:0, done:1 } (synthesized by Sema z_actor_ret_ty);
/// State union = { running:0, yielded:1, resuming:2, done:3, canceled:4 } (Task.state).
/// enumValueFieldIndex reads tag values by order; keep in sync when reordering the enums.
const z_actor_yielded: u32 = 0;
const z_actor_done: u32 = 1;
const z_state_running: u32 = 0;
const z_state_yielded: u32 = 1;
const z_state_resuming: u32 = 2;
const z_state_done: u32 = 3;
const z_state_canceled: u32 = 4;

// ==== Part 2: AIR reader helpers (airViewOf/tagOf/dataOf/...) ====
/// AIR layout/emission helpers: upstream trailing-layout knowledge lives only here, so
/// logic functions below stay on the semantic backbone. Port touches this section.
/// Views rebuild on every call: appends may reallocate, never hold one across appends.

/// Read-only AIR view over the live Sema tables.
fn airViewOf(sema: *const Sema) Air {
    return .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
}

/// Live-fetch one instruction tag (single bounds point for the per-inst read).
fn tagOf(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Tag {
    return sema.air_instructions.items(.tag)[@intFromEnum(inst)];
}

/// Live-fetch one instruction data payload (see tagOf).
fn dataOf(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Data {
    return sema.air_instructions.items(.data)[@intFromEnum(inst)];
}

/// Mutable handle to one instruction's data slot (write counterpart of dataOf; take it
/// fresh per write - appends may reallocate the backing store).
fn dataPtrOf(sema: *Sema, inst: Air.Inst.Index) *Air.Inst.Data {
    return &sema.air_instructions.items(.data)[@intFromEnum(inst)];
}

/// Store one instruction tag (write counterpart of tagOf; same fresh-per-write rule).
fn setTag(sema: *Sema, inst: Air.Inst.Index, tag: Air.Inst.Tag) void {
    sema.air_instructions.items(.tag)[@intFromEnum(inst)] = tag;
}

/// Store a fresh extra payload offset into a container inst. The carrier follows the
/// tag (ty_pl for block/loop, pl_op for cond_br/try) - one place encoding that mapping.
fn setPayload(sema: *Sema, inst: Air.Inst.Index, payload: u32) void {
    const data_ptr = dataPtrOf(sema, inst);
    switch (tagOf(sema, inst)) {
        .block, .loop => data_ptr.ty_pl.payload = payload,
        .cond_br, .@"try" => data_ptr.pl_op.payload = payload,
        else => gateFail("payload-carrying container tag only"),
    }
}

/// Trailing instruction table after an extra payload (block bodies, cond arms, call args).
/// Same machine as Air.getMainBody (upstream @ptrCast idiom for the untyped trailing).
/// Private primitive behind BodyRef.get: immediate use only, never bind the result across a
/// statement that may append (any growth reallocates and dangles it - take a BodyRef instead).
fn bodyOf(extra: []const u32, end: usize, len: u32) []const Air.Inst.Index {
    return @ptrCast(extra[end..][0..len]);
}

/// Offset-based body handle: the only sanctioned way to hold a body across statements.
///
/// Lowering both reads and grows air_extra, and Zig has no borrow checking, so a native
/// slice taken before a growth quietly becomes a pointer into freed memory (in a release
/// build the slots then hold whatever the allocator left there - the silent-miscompile
/// class, the worst outcome: debug builds at least fill freed memory with 0xAA). The
/// lowering tables are append-only within one lowering attempt (existing elements never move
/// logically, only the backing store moves), so an (offset, len) pair stays valid across any
/// growth: the base is re-derived from sema on every read, and the handle carries no stale
/// state. Orphaned payloads are never freed either (rollback only trims the length), so even
/// a logically stale offset reads old-but-mapped memory, never freed garbage.
///
/// Load-bearing invariants, stated once here:
/// 1. Append-only: nothing compacts or removes air_extra entries during lowering (the only
///    length shrink in the pass is ZSnapshot.restore, i.e. rollback itself).
/// 2. No cross-rollback use: a handle must not outlive the lowering attempt that created it
///    (all handles are function-local; restore truncates the length, tripping the check).
/// Both violations fail loud in get, with runtime safety on or off.
///
/// Consumption rules (the whole point of the type - a native slice bakes in the base
/// pointer and dangles on the next growth, so):
/// R1. A get() result is never bound to a name; every consumption point calls get() itself,
///     re-deriving the base live. A bound slice is a future dangling read.
/// R2. Iteration always goes through BodyCursor (per-iteration get inside next()); never a
///     for over a get() slice when the loop body can append to the same table - the for
///     captures its slice once, up front, and appends mid-loop corrupt it. Appends to the
///     *other* table never move this backing store (separate ArrayLists), so cross-table
///     loops stay exact either way.
/// R3. Loops that rewrite the iterated body itself snapshot to an owned buffer first (live
///     re-reads would observe partial writes); the handle stays valid, the copy detaches.
/// R4. Single-statement whole-slice consumption (owned copies, length checks) uses get()
///     directly: no statement intervenes, so no growth can land in between.
/// Handles cover sema-backed bodies only. Owned side buffers are stable by ownership (their
/// only hazard is same-buffer append-while-iterate, audited separately - see audit script);
/// mixed-provenance iterations in append-free functions stay raw slices by necessity.
const BodyRef = struct {
    sema: *const Sema, // borrow source: base re-derived live on every read (Walker precedent)
    off: u32,
    len: u32,
    extra_len: usize, // air_extra length at creation; shrink-only movement means rollback

    fn get(self: BodyRef) []const Air.Inst.Index {
        const items = self.sema.air_extra.items;
        const end: usize = @as(usize, self.off) + self.len;
        if (end > items.len or items.len < self.extra_len)
            ice("stale body handle (off={d} len={d} taken={d} live={d})", .{
                self.off, self.len, self.extra_len, items.len,
            });
        return @ptrCast(items[self.off..][0..self.len]);
    }

    /// Random access through the live base (see BodyRef): one element out, no slice held.
    fn at(self: BodyRef, idx: usize) Air.Inst.Index {
        return self.get()[idx];
    }

    /// Whole-body iteration cursor (validates the handle eagerly, so a bad handle fails at
    /// the loop head, never mid-loop).
    fn cursor(self: BodyRef) BodyCursor {
        return self.range(0, self.len);
    }

    /// Sub-range iteration cursor [lo, hi); bounds checked eagerly against the live body.
    fn range(self: BodyRef, lo: usize, hi: usize) BodyCursor {
        const live_len = self.get().len;
        if (hi > live_len or lo > hi)
            ice("body cursor range [{d},{d}) over len {d}", .{ lo, hi, live_len });
        return .{ .body = self, .pos = @intCast(lo), .end = @intCast(hi) };
    }
};

/// Offset-based iteration cursor: the loop form of BodyRef (see R2). Each next() re-derives
/// the base from the live tables, so appends inside the loop body - to either table - cannot
/// corrupt the iteration. The cursor itself is pure offsets (no heap, no lifetimes); sema
/// threads explicitly per call. pos reads the upcoming index (last yielded = pos - 1), so
/// enumerate-style loops need no separate counter.
const BodyCursor = struct {
    body: BodyRef,
    pos: u32,
    end: u32,

    fn next(self: *BodyCursor) ?Air.Inst.Index {
        if (self.pos >= self.end) return null;
        const member = self.body.get()[self.pos];
        self.pos += 1;
        return member;
    }
};

/// Compiler-internal-error crash: loud in every build mode (unlike debug.assert, which is
/// stripped without runtime safety). Reserved for states proving the lowering tables were
/// misread or rolled back under a live handle - continuing would risk a silent miscompile,
/// which is strictly worse than refusing to compile.
fn ice(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.panic("z_lower ICE: " ++ fmt, args);
}

/// Post-rewrite fail-fast for a gate-guaranteed invariant: the surveys proved this cannot
/// happen, so a hit means a gate bug or input that differs from what was surveyed. Loud and
/// optimize-level independent by construction -- `unreachable` is undefined behavior in a
/// Release-built compiler (the guard can be optimized away and execution continues with
/// garbage), while the pass's safety net must never depend on how the compiler itself was
/// built. See docs/zpass-policy.md ("optimize-level sensitivity of the fail-fast primitives").
fn gateFail(comptime why: []const u8) noreturn {
    ice("gate-guaranteed invariant violated: " ++ why, .{});
}

/// Always-on check for an invariant the pass itself must uphold. std.debug.assert is compiled
/// out without runtime safety and then falls through on whatever memory holds; this one panics
/// loudly in every build mode. Prefer gateFail where the bad path is unreachable by
/// construction (value positions, `orelse`, `else =>`) and the value must still be produced.
fn assertAlways(ok: bool, comptime why: []const u8) void {
    if (!ok) gateFail(why);
}

/// Borrow a body as an offset handle (see BodyRef). end/len are values, immune to realloc.
fn borrowBody(sema: *const Sema, end: usize, len: u32) BodyRef {
    return .{ .sema = sema, .off = @intCast(end), .len = len, .extra_len = sema.air_extra.items.len };
}

/// Convert a just-borrowed body slice into an offset handle (see BodyRef). The slice must lie
/// within the live backing store (true when no append happened since the borrow); otherwise
/// fail loud instead of minting a handle to freed memory. Empty bodies carry no pointer, so
/// they convert trivially (the rollback tripwire still applies on read).
fn bodyRefOf(sema: *const Sema, body: []const Air.Inst.Index) BodyRef {
    const items = sema.air_extra.items;
    if (body.len == 0) return .{ .sema = sema, .off = 0, .len = 0, .extra_len = items.len };
    const base = @intFromPtr(items.ptr);
    const start = @intFromPtr(body.ptr);
    const byte_off = start -| base; // saturating: underflow must reach the ice below, not trap here
    if (start < base or byte_off % @sizeOf(u32) != 0 or
        byte_off / @sizeOf(u32) + body.len > items.len)
        ice("body slice outside live extra (len={d} live={d})", .{ body.len, items.len });
    return .{
        .sema = sema,
        .off = @intCast(byte_off / @sizeOf(u32)),
        .len = @intCast(body.len),
        .extra_len = items.len,
    };
}

/// Collect every `alloc` reachable from the function body into `out`, ascending by instruction
/// index.
///
/// The body tree rather than the whole instruction array: Sema appends instructions that belong
/// to no body, and one of them is tagged `alloc`. It carries the type of a generic call's
/// runtime argument (Sema.analyzeCall: "We need a dummy instruction with this type ... it will
/// never be referenced at runtime"), so its `ty` field holds an arbitrary argument type instead
/// of a pointer. Read as a var slot it asks for the pointee of, say, `usize` and hits
/// `unreachable` in InternPool; an argument that happens to be a pointer would instead claim a
/// frame slot nothing uses. A var is declared in a body, so the body tree is also where slots
/// may come from.
fn collectBodyAllocs(
    sema: *const Sema,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    return collectBodyTagged(sema, .alloc, out, gpa);
}

/// Collect every reachable body member carrying `want` (top-level and nested alike), ascending
/// by index: the order the old whole-array scan produced, so slot numbering is unchanged wherever
/// the two agree on the set. Nested members matter to the in-place marker rewrites too --
/// `@task().canceling` keeps its z_task inside the if-arm's block, and a top-level-only scan left
/// that marker behind (the leaf lowered fine, then assertLowered rolled it all back).
fn collectBodyTagged(
    sema: *const Sema,
    want: Air.Inst.Tag,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    out.clearRetainingCapacity();
    try collectBodyTaggedIn(sema, airViewOf(sema).getMainBody(), want, out, gpa);
    std.mem.sort(Air.Inst.Index, out.items, {}, struct {
        fn lessThan(_: void, lhs: Air.Inst.Index, rhs: Air.Inst.Index) bool {
            return @intFromEnum(lhs) < @intFromEnum(rhs);
        }
    }.lessThan);
}

/// Recursive half of collectBodyTagged: descend into every tag that carries a body, so a member
/// nested in any of them is still found.
fn collectBodyTaggedIn(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    want: Air.Inst.Tag,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const extra = sema.air_extra.items;
    const view = airViewOf(sema);
    for (body) |inst| {
        const idx = @intFromEnum(inst);
        if (tags[idx] == want) try out.append(gpa, inst);
        switch (tags[idx]) {
            .block, .loop => {
                const block_extra = view.extraData(Air.Block, datas[idx].ty_pl.payload);
                try collectBodyTaggedIn(sema, bodyOf(extra, block_extra.end, block_extra.data.body_len), want, out, gpa);
            },
            .dbg_inline_block => {
                const block_extra = view.extraData(Air.DbgInlineBlock, datas[idx].ty_pl.payload);
                try collectBodyTaggedIn(sema, bodyOf(extra, block_extra.end, block_extra.data.body_len), want, out, gpa);
            },
            .cond_br => {
                const cond_extra = view.extraData(Air.CondBr, datas[idx].pl_op.payload);
                const then_len: usize = cond_extra.data.then_body_len;
                try collectBodyTaggedIn(sema, bodyOf(extra, cond_extra.end, @intCast(then_len)), want, out, gpa);
                try collectBodyTaggedIn(sema, bodyOf(extra, cond_extra.end + then_len, cond_extra.data.else_body_len), want, out, gpa);
            },
            .@"try", .try_cold => {
                const try_extra = view.extraData(Air.Try, datas[idx].pl_op.payload);
                try collectBodyTaggedIn(sema, bodyOf(extra, try_extra.end, try_extra.data.body_len), want, out, gpa);
            },
            .try_ptr, .try_ptr_cold => {
                const try_extra = view.extraData(Air.TryPtr, datas[idx].ty_pl.payload);
                try collectBodyTaggedIn(sema, bodyOf(extra, try_extra.end, try_extra.data.body_len), want, out, gpa);
            },
            .switch_br, .loop_switch_br => {
                var cases = view.unwrapSwitch(inst).iterateCases();
                while (cases.next()) |case| try collectBodyTaggedIn(sema, bodyRefOf(sema, case.body).get(), want, out, gpa);
                try collectBodyTaggedIn(sema, bodyRefOf(sema, cases.elseBody()).get(), want, out, gpa);
            },
            else => {},
        }
    }
}

/// struct_field_ptr payload slot (centralizes the Air.StructField layout).
fn appendFieldPayload(sema: *Sema, operand: Air.Inst.Ref, field: u32) !u32 {
    return sema.addExtra(Air.StructField{ .struct_operand = operand, .field_index = field });
}

/// Frame spill slot = base + index (usize and u32 callers both coerce in).
fn spillSlot(base: u32, i: usize) u32 {
    return base + @as(u32, @intCast(i));
}

/// ActorRet tag value as an AIR ref (tag order = the state enum constants above).
fn actorFieldRef(pt: Zcu.PerThread, actor_ty: Type, field: u32) !Air.Inst.Ref {
    return Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, field)).toIntern());
}

// ==== Part 3: frame/task routing (BaseRefs/routeTopInst/seg*) ====
/// Base interned types/refs every comp-lowering domain derives identically (leaf,
/// loop-fast and plant used to hand-roll the same ~15 derivation lines each; drive/spawn
/// keep their own blocks - the member set differs). Pure intern-pool values: one derive
/// call per domain at entry, then unwrap only the members used here. The mutex for the
/// actor ret type lives in actorRetTyOf (call it first - it doubles as the gate).
const BaseRefs = struct {
    u32_ty: Type,
    usize_ty: Type,
    u32_ref: Air.Inst.Ref,
    usize_ref: Air.Inst.Ref,
    zero_u32: Air.Inst.Ref,
    u32_ptr_ref: Air.Inst.Ref,
    yielded_ref: Air.Inst.Ref,
    done_ref: Air.Inst.Ref,
    anyopaque_ptr_ty: Type,
    anyopaque_ptr_ref: Air.Inst.Ref,
    opt_anyopaque_ty: Type,
    opt_anyopaque_ref: Air.Inst.Ref,
    null_opt: Air.Inst.Ref,

    fn derive(pt: Zcu.PerThread, actor_ty: Type) Zcu.SemaError!BaseRefs {
        const u32_ty = Type.fromInterned(.u32_type);
        const usize_ty = Type.fromInterned(.usize_type);
        const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
        const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
        return .{
            .u32_ty = u32_ty,
            .usize_ty = usize_ty,
            .u32_ref = Air.internedToRef(u32_ty.toIntern()),
            .usize_ref = Air.internedToRef(usize_ty.toIntern()),
            .zero_u32 = Air.internedToRef((try pt.intValue(u32_ty, 0)).toIntern()),
            .u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern()),
            .yielded_ref = try actorFieldRef(pt, actor_ty, z_actor_yielded),
            .done_ref = try actorFieldRef(pt, actor_ty, z_actor_done),
            .anyopaque_ptr_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern()),
            .opt_anyopaque_ref = Air.internedToRef(opt_anyopaque_ty.toIntern()),
            .null_opt = Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern()),
            .anyopaque_ptr_ty = anyopaque_ptr_ty,
            .opt_anyopaque_ty = opt_anyopaque_ty,
        };
    }
};

/// Actor ret type of the function being lowered (set by Sema per z function;
/// mutex-guarded read). Null = not an actor function - every comp domain gates on this
/// before deriving base refs.
fn actorRetTyOf(zcu: *Zcu) ?Type {
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    if (zcu.z_actor_ret_ty == .none) return null;
    return .fromInterned(zcu.z_actor_ret_ty);
}

/// Top-level inst routing: no stations yet -> pre_code, else the current last segment.
fn routeTopInst(
    sites_len: usize,
    segments: *std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)),
    pre_code: *std.ArrayListUnmanaged(Air.Inst.Index),
    gpa: std.mem.Allocator,
    inst: Air.Inst.Index,
) !void {
    if (sites_len == 0) {
        try pre_code.append(gpa, inst);
    } else {
        try segments.items[segments.items.len - 1].append(gpa, inst);
    }
}

/// Air sanity check that the freshly lowered AIR still describes itself consistently.
///
/// Lowering reads and rewrites one air_extra array, and Zig has no borrow checking: a slice
/// taken before the array grows points into freed memory. In a release build the body then
/// holds whatever the allocator left behind, an instruction index that names nothing or a
/// payload extent that runs off the array, and nothing complains until something much later
/// walks that body. Verifying what the array claims about itself reports the corruption next
/// to the rewrite that caused it. Runs in every build mode: the tripwire must not depend on
/// the compiler's own optimize mode (see docs/zpass-policy.md).
///
/// Member uniqueness is deliberately not checked here (see verifyIncomingAir): the rewrite
/// re-lists one value under several roads (segment replay), so a repeated member is a normal
/// shape once the pass has run.
fn verifyLoweredAir(sema: *const Sema) void {
    verifyBody(sema, airViewOf(sema).getMainBody(), 0, &.{});
}

/// Air sanity for the AIR Sema hands to the pass, before any pass mutation: the same walk plus
/// member uniqueness. A body list extended over stale capacity (a producer-side length/index
/// mixup) reads as recycled bytes -- an index naming nothing (bounds check) or one that repeats
/// (here); either way the pass would otherwise lower silent garbage or panic mid-rewrite, far
/// from the cause. One membership bitmap per call, so repeats across bodies are caught too.
/// Recycled bytes that happen to name a live, not-yet-listed instruction stay undetectable (a
/// body list is just numbers): diagnosis aid, not a verifier.
/// Runs in every build mode (the tripwire must not depend on the compiler's own optimize mode,
/// see docs/zpass-policy.md); only the allocation-failure path below is skipped.
fn verifyIncomingAir(sema: *const Sema) void {
    const inst_count: usize = sema.air_instructions.len;
    const seen = sema.gpa.alloc(u64, (inst_count + 63) / 64) catch {
        // A few bytes per instruction; allocation failure is practically impossible here and
        // this walk is a diagnosis, so skipping beats aborting an otherwise fine compile.
        return;
    };
    defer sema.gpa.free(seen);
    @memset(seen, 0);
    verifyBody(sema, airViewOf(sema).getMainBody(), 0, seen);
}

fn verifyBody(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    depth: usize,
    seen: []u64,
) void {
    // Deeper than any written body; the walkers report runaway nesting on their own.
    if (depth > 64) return;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const inst_count = tags.len;
    const extra_len: usize = sema.air_extra.items.len;
    const view = airViewOf(sema);
    for (body) |inst| {
        const idx = @intFromEnum(inst);
        // A body member names an instruction that exists (ice, not assert: the panic message
        // is the diagnosis, and the pass would otherwise read it out of bounds deeper in).
        if (idx >= inst_count) ice("body member %{d} out of range (air len {d})", .{ idx, inst_count });
        if (seen.len != 0) {
            const bit = @as(u64, 1) << @intCast(idx & 63);
            if (seen[idx >> 6] & bit != 0) ice("body member %{d} repeated", .{idx});
            seen[idx >> 6] |= bit;
        }
        switch (tags[idx]) {
            .block, .loop => {
                const extra = view.extraData(Air.Block, datas[idx].ty_pl.payload);
                if (extra.end + extra.data.body_len > extra_len) gateFail("block body window out of range");
                verifyBody(sema, bodyOf(sema.air_extra.items, extra.end, extra.data.body_len), depth + 1, seen);
            },
            .cond_br => {
                const extra = view.extraData(Air.CondBr, datas[idx].pl_op.payload);
                const then_len: usize = extra.data.then_body_len;
                const else_len: usize = extra.data.else_body_len;
                if (extra.end + then_len + else_len > extra_len) gateFail("cond_br body window out of range");
                verifyBody(sema, bodyOf(sema.air_extra.items, extra.end, @intCast(then_len)), depth + 1, seen);
                verifyBody(
                    sema,
                    bodyOf(sema.air_extra.items, extra.end + then_len, @intCast(else_len)),
                    depth + 1,
                    seen,
                );
            },
            .@"try" => {
                const extra = view.extraData(Air.Try, datas[idx].pl_op.payload);
                if (extra.end + extra.data.body_len > extra_len) gateFail("try body window out of range");
                verifyBody(sema, bodyOf(sema.air_extra.items, extra.end, extra.data.body_len), depth + 1, seen);
            },
            else => {},
        }
    }
}

/// Frame layout builder. A frame is a tuple whose field order is the contract every body kind
/// shares: the program counter first, the user parameters next, then the variable slots, the
/// child union, the carrier slots and finally the spill-like slots (cond-station result,
/// val-spills, loop crossings). Callers hand in the slot sets, so a layout stays a pure
/// function of those sets instead of tracking the shape of the body that asked for it.
///
/// Role discipline: appends must follow the canonical group order above; a group may be
/// absent but the order never moves backwards (debug-checked). The accessors below answer
/// the group positions, so the `+1/+2/+3` slot arithmetic lives here once instead of at
/// every construction site.
const FrameLayout = struct {
    types: std.ArrayListUnmanaged(InternPool.Index) = .empty,
    values: std.ArrayListUnmanaged(InternPool.Index) = .empty,
    // Group starts; only meaningful for groups the caller appended (see the has_ flags).
    // pc_end/param_count stay total: the var zone always starts right after them, so an
    // empty var group still has a well-defined base (empty groups occupy zero width).
    pc_end: u32 = 0,
    param_count: u32 = 0,
    var_start: u32 = 0,
    child_start: u32 = 0,
    carrier_start: u32 = 0,
    spill_start: u32 = 0,
    has_vars: bool = false,
    has_child: bool = false,
    has_carriers: bool = false,
    has_spill_like: bool = false,
    // Highest group rank appended so far (pc = 0, params = 1, vars = 2, child = 3,
    // carriers = 4, spill-like = 5); later appends must not move backwards.
    stage: u8 = 0,

    fn deinit(self: *FrameLayout, gpa: std.mem.Allocator) void {
        self.types.deinit(gpa);
        self.values.deinit(gpa);
    }

    fn advance(self: *FrameLayout, rank: u8) void {
        std.debug.assert(self.stage <= rank);
        self.stage = rank;
    }

    /// Append a slot holding a comptime value and return the field index it took.
    fn appendValue(
        self: *FrameLayout,
        gpa: std.mem.Allocator,
        ty: InternPool.Index,
        value: InternPool.Index,
    ) !u32 {
        try self.types.append(gpa, ty);
        try self.values.append(gpa, value);
        return @intCast(self.types.items.len - 1);
    }

    /// Append a slot whose value is only known at runtime.
    fn appendSlot(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !u32 {
        return self.appendValue(gpa, ty, .none);
    }

    fn appendPc(self: *FrameLayout, gpa: std.mem.Allocator) !void {
        std.debug.assert(self.types.items.len == 0);
        self.advance(0);
        _ = try self.appendSlot(gpa, .u32_type);
        self.pc_end = @intCast(self.types.items.len);
    }

    fn appendParam(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !void {
        self.advance(1);
        _ = try self.appendSlot(gpa, ty);
        self.param_count += 1;
    }

    fn appendVar(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !u32 {
        self.advance(2);
        if (!self.has_vars) {
            self.var_start = @intCast(self.types.items.len);
            self.has_vars = true;
        }
        return self.appendSlot(gpa, ty);
    }

    fn appendChild(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !u32 {
        self.advance(3);
        std.debug.assert(!self.has_child);
        self.child_start = @intCast(self.types.items.len);
        self.has_child = true;
        return self.appendSlot(gpa, ty);
    }

    fn appendCarriers(
        self: *FrameLayout,
        gpa: std.mem.Allocator,
        frame_ty: InternPool.Index,
        task_ty: InternPool.Index,
        result_ty: InternPool.Index,
    ) !void {
        self.advance(4);
        std.debug.assert(!self.has_carriers);
        self.carrier_start = @intCast(self.types.items.len);
        self.has_carriers = true;
        _ = try self.appendSlot(gpa, frame_ty);
        _ = try self.appendSlot(gpa, task_ty);
        _ = try self.appendSlot(gpa, result_ty);
    }

    fn appendSpillLike(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !u32 {
        self.advance(5);
        if (!self.has_spill_like) {
            self.spill_start = @intCast(self.types.items.len);
            self.has_spill_like = true;
        }
        return self.appendSlot(gpa, ty);
    }

    /// First variable slot. Total: with no vars appended the base is the position right
    /// after the params (an empty var group occupies zero width there).
    fn varBase(self: *const FrameLayout) u32 {
        if (self.has_vars) return self.var_start;
        return self.pc_end + self.param_count;
    }

    fn childSlot(self: *const FrameLayout) u32 {
        std.debug.assert(self.has_child);
        return self.child_start;
    }

    fn carrierBase(self: *const FrameLayout) u32 {
        std.debug.assert(self.has_carriers);
        return self.carrier_start;
    }

    fn carrierFrame(self: *const FrameLayout) u32 {
        return self.carrierBase();
    }

    fn carrierTask(self: *const FrameLayout) u32 {
        return self.carrierBase() + 1;
    }

    fn carrierResult(self: *const FrameLayout) u32 {
        return self.carrierBase() + 2;
    }

    /// First spill-like slot. When the caller appended none, the base is the position
    /// right after the carriers (a base nothing reads: no slot, no reader).
    fn spillBase(self: *const FrameLayout) u32 {
        if (self.has_spill_like) return self.spill_start;
        std.debug.assert(self.has_carriers);
        return self.carrier_start + 3;
    }

    /// Close the layout into the frame tuple type. Field indices stay valid afterwards.
    fn tupleType(self: *const FrameLayout, gpa: std.mem.Allocator, pt: Zcu.PerThread) !Type {
        const zcu = pt.zcu;
        const ip = &zcu.intern_pool;
        return .fromInterned(try ip.getTupleType(gpa, pt.tid, .{
            .types = self.types.items,
            .values = self.values.items,
        }));
    }
};

/// Frame access material shared by every body kind: the cast frame pointer, the program
/// counter slot pointer and the dispatch base address. Synthesis only; placement in the
/// emitted body stays with the caller (the leaf assembles the parts after the entry label,
/// the compositor paths append them at the body head), because the shape-driven rewrites
/// around them interleave with their own body's decisions.
const FrameAccess = struct {
    casted_idx: Air.Inst.Index,
    pc_ptr_idx: Air.Inst.Index,
    base_idx: Air.Inst.Index,
};

fn emitFrameAccess(
    writer: *LowerWriter,
    frame_ptr_ref: Air.Inst.Ref,
    frame_arg_ref: Air.Inst.Ref,
    u32_ptr_ref: Air.Inst.Ref,
    usize_ref: Air.Inst.Ref,
) Zcu.SemaError!FrameAccess {
    const casted_idx = try writer.appendBitcast(frame_ptr_ref, frame_arg_ref);
    const pc_ptr_idx = try writer.appendFieldPtr(u32_ptr_ref, casted_idx.toRef(), z_frame_field_pc);
    const base_idx = try writer.appendZLabelAddr(0, usize_ref);
    return .{ .casted_idx = casted_idx, .pc_ptr_idx = pc_ptr_idx, .base_idx = base_idx };
}

/// One frame parameter load: the slot pointer plus the load, the unit both the leaf and the
/// compositor hand to their operand rewriter (the rewriter stays per body kind because each
/// one decides which uses are live and what a failed rewrite means).
const ParamLoad = struct {
    field_ptr: Air.Inst.Index,
    load: Air.Inst.Index,
};

fn emitParamLoad(
    pt: Zcu.PerThread,
    writer: *LowerWriter,
    casted_idx: Air.Inst.Index,
    arg_inst: Air.Inst.Index,
    field: u32,
) Zcu.SemaError!ParamLoad {
    const arg_ty = dataOf(writer.sema, arg_inst).arg.ty.toType();
    const arg_ref = Air.internedToRef(arg_ty.toIntern());
    const arg_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(arg_ty)).toIntern());
    const field_ptr = try writer.appendFieldPtr(arg_ptr_ref, casted_idx.toRef(), field);
    const param_load = try writer.appendLoad(arg_ref, field_ptr.toRef());
    return .{ .field_ptr = field_ptr, .load = param_load };
}

/// Non-void result location: unwrap the hidden result argument (`?*anyopaque`) and cast it
/// to `*R`. Derived once at the entry, so it stays valid across resumes.
const ResultPointer = struct {
    ref: Air.Inst.Ref,
    insts: [2]Air.Inst.Index,
};

fn emitResultPointer(
    pt: Zcu.PerThread,
    writer: *LowerWriter,
    anyopaque_ptr_ref: Air.Inst.Ref,
    result_arg_ref: Air.Inst.Ref,
    result_ty: Type,
) Zcu.SemaError!ResultPointer {
    const optional_value = try writer.appendOptionalPayload(anyopaque_ptr_ref, result_arg_ref);
    const result_ptr_cast = try writer.appendBitcast(
        Air.internedToRef((try pt.singleMutPtrType(result_ty)).toIntern()),
        optional_value.toRef(),
    );
    return .{ .ref = result_ptr_cast.toRef(), .insts = .{ optional_value, result_ptr_cast } };
}

/// Entry dispatch material: load the program counter, widen it, compute the resume address
/// and dispatch through the indirect branch table. The label that follows the dispatch is
/// the caller's (first entry lands on label 0); arm shapes derive a fresh counter pointer
/// and pass it here instead of the prologue one.
const EntryDispatch = struct {
    pc_idx: Air.Inst.Index,
    pc_wide_idx: Air.Inst.Index,
    jump_target_idx: Air.Inst.Index,
    dispatch_idx: Air.Inst.Index,
};

fn emitEntryDispatch(
    writer: *LowerWriter,
    pc_ptr_ref: Air.Inst.Ref,
    base_ref: Air.Inst.Ref,
    u32_ref: Air.Inst.Ref,
    usize_ref: Air.Inst.Ref,
    dispatch_ids: []const u32,
) Zcu.SemaError!EntryDispatch {
    const pc_idx = try writer.appendLoad(u32_ref, pc_ptr_ref);
    const pc_wide_idx = try writer.appendIntcast(usize_ref, pc_idx.toRef());
    const jump_target_idx = try writer.appendAdd(base_ref, pc_wide_idx.toRef());
    const dispatch_idx = try writer.appendZIndirectBr(jump_target_idx.toRef(), dispatch_ids);
    return .{
        .pc_idx = pc_idx,
        .pc_wide_idx = pc_wide_idx,
        .jump_target_idx = jump_target_idx,
        .dispatch_idx = dispatch_idx,
    };
}

/// Census markers and register at the end of analyzeFnBodyInner; straight-line leaf rewrite.
pub fn zLowerFnBody(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const func = zcu.funcInfo(func_index);
    const is_z_fn = Type.fromInterned(func.ty).isZFn(zcu);

    var record: ZFnRecord = .{ .is_z_fn = is_z_fn };
    const tags = sema.air_instructions.items(.tag);
    for (tags) |tag| {
        switch (tag) {
            .@"z_call" => record.z_call_count += 1,
            .z_spawn => record.z_spawn_count += 1,
            .z_yield => record.z_yield_count += 1,
            .z_resume => record.z_resume_count += 1,
            .z_cancel => record.z_cancel_count += 1,
            .z_task => record.z_task_count += 1,
            else => {},
        }
        // z_yield/z_task may only appear inside z_fn bodies (gated by AstGen;
        // z_fn cannot be inline so inlining cannot carry them along; markers are
        // banned in comptime blocks). Violation = Sema-side bug.
        assertAlways(tag != .z_yield or is_z_fn, "z_yield outside a z_fn body");
        assertAlways(tag != .z_task or is_z_fn, "z_task outside a z_fn body");
    }

    log.debug("func {} is_z_fn={} markers call={} spawn={} yield={} resume={} cancel={} task={}", .{
        func_index,     is_z_fn,
        record.z_call_count,   record.z_spawn_count,
        record.z_yield_count,  record.z_resume_count,
        record.z_cancel_count, record.z_task_count,
    });

    // Pure leaf (has yield, no driver markers; z_task is expanded in place by the pass)
    // -> frame+dispatch rewrite. Skip on any shape mismatch (leftover markers ->
    // codegen reports TODO, baseline behavior unchanged).
    if (is_z_fn and record.z_yield_count > 0 and record.z_spawn_count == 0 and record.z_call_count == 0 and
        record.z_resume_count == 0 and record.z_cancel_count == 0)
    {
        // Snapshot + assert + rollback (restore the pre-lowering state on anything
        // but success; leftover markers -> TODO; orphaned mutations never leak -
        // the institutional backstop of the mutate-then-read-only principle).
        var leaf_snapshot = try ZSnapshot.capture(sema);
        defer leaf_snapshot.release(sema);
        // The flat emitter owns a leaf body whenever its scope gate admits it; a decline
        // restores the state at the gate and the shape-driven pass keeps the case.
        const ok_leaf = blk: {
            if (enable_flat_cfg_spike) {
                var flat_snapshot = try ZSnapshot.capture(sema);
                defer flat_snapshot.release(sema);
                if (try flatCfgEmitPlan(pt, func_index, sema)) break :blk true;
                flat_snapshot.restore(sema);
                dropFrameKeys(pt, func_index);
            }
            break :blk try lowerLeaf(pt, func_index, sema);
        };
        if (ok_leaf and try assertLowered(sema)) {
            record.lowered_leaf = true;
        } else {
            if (ok_leaf) log.debug("zassert leaf rollback func={}", .{@intFromEnum(func_index)});
            leaf_snapshot.restore(sema);
            dropFrameKeys(pt, func_index);
        }
    }

    // Pure-forwarding compositor (has z_call, no yield/spawn/resume/cancel)
    // -> dual-block expansion (skip when the callee is unregistered or the shape
    // mismatches; leftover markers preserve the baseline).
    if (is_z_fn and record.z_call_count > 0 and record.z_yield_count == 0 and record.z_spawn_count == 0 and
        record.z_resume_count == 0 and record.z_cancel_count == 0)
    {
        var comp_snapshot = try ZSnapshot.capture(sema);
        defer comp_snapshot.release(sema);
        const ok_comp = try lowerCompositor(pt, func_index, sema);
        if (ok_comp and try assertLowered(sema)) {
            record.lowered_comp = true;
        } else {
            if (ok_comp) log.debug("zassert comp rollback func={}", .{@intFromEnum(func_index)});
            comp_snapshot.restore(sema);
            dropFrameKeys(pt, func_index);
        }
    }

    // Expand top-level spawn/resume/cancel in plain fns (spawn inside z_fn belongs to
    // the driver layer; cancel inside z_fn (the compositor drives subtasks) is left
    // for later implementation). The order is no longer load-bearing: the drive takes the
    // actor out of the task head instead of the spawn chain, and spawn expansion only
    // rewrites its own markers (z_spawn -> wrap payload, the spawn's z_call -> dbg no-op).
    // Both are append-only synthesizers (value/index references stay stable).
    // Termination: each inner loop always consumes one marker per round (success -> tag
    // gone, failure -> skipped), monotonically decreasing so it converges with no cap.
    if (!is_z_fn and (record.z_spawn_count > 0 or record.z_resume_count > 0 or record.z_cancel_count > 0)) {
        try expandDrive(pt, sema);
        try expandSpawn(pt, func_index, sema);
    }

    verifyLoweredAir(sema);

    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    try zcu.z_lower_fns.put(gpa, func_index, record);
}

/// z-pass: segment-number sentinel (TOP passthrough: args/annotations dominate the whole
/// body; same value as the old chunk TOP).
const seg_top: u32 = std.math.maxInt(u32);

/// z-pass: TOP passthrough tag set. The sole source used by segOf and the narrow gate.
fn isSegTop(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => true,
        else => false,
    };
}

/// Debug decorations of the wider family: the statement markers above plus the variable
/// bindings. The bindings do carry an operand, but they have no effect and the pass already
/// reorders them freely (see the dbg late emission in plantPrepare), so an admission gate can
/// walk past them the same way. Separate from isDbgDecoration: the narrow predicate is what
/// the reordering code keys on, widening it there would change that unit's behaviour.
fn isAnyDbgDecoration(tag: Air.Inst.Tag) bool {
    return isDbgDecoration(tag) or switch (tag) {
        .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => true,
        else => false,
    };
}

/// Debug-decoration statement: carries no value and no side effect, so every admission
/// gate walks past it. Single predicate so the tag pair is spelled once.
fn isDbgDecoration(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .dbg_stmt, .dbg_empty_stmt => true,
        else => false,
    };
}

/// z-pass segment-number function (used by the edge classifier; plant emission walks the
/// survey body tree instead). A straight-line body segment number = the count of
/// strictly-earlier z_yields. null = off-body member; TOP tag -> seg_top.
fn segOf(
    tags: []const Air.Inst.Tag,
    pos_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    yields: []const u32,
    inst: Air.Inst.Index,
) ?u32 {
    const segment_pos = pos_of.get(inst) orelse return null;
    if (isSegTop(tags[@intFromEnum(inst)])) return seg_top;
    return segAt(yields, segment_pos);
}

/// Segment-number core (yields ascending; count of strictly-earlier suspend points).
fn segAt(yields: []const u32, segment_pos: u32) u32 {
    var segment: u32 = 0;
    for (yields) |yield_pos| {
        if (yield_pos < segment_pos) segment += 1 else break;
    }
    return segment;
}

/// Nested position projection (outermost top-level container position; a straight-line
/// body always hits directly). Direct lookup at top level; nested positions walk up via
/// body_of (a container shares the chunk with its members, so projection is chunk
/// membership). Missing membership -> null (fail-loud; callers fall back to TODO as before).
fn outerTopPos(
    survey: *const CfgSurvey,
    pos_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    inst: Air.Inst.Index,
) ?u32 {
    if (pos_of.get(inst)) |segment_pos| return segment_pos;
    var current = inst;
    while (true) {
        const body_idx = survey.body_of.get(current) orelse return null;
        if (body_idx == 0) break; // current is already a top-level member
        current = survey.bodies.items[body_idx].owner orelse return null;
    }
    return pos_of.get(current);
}

/// Position of an instruction inside a suspend body: the direct member's index, or for a
/// deeper nested member the index of its outermost ancestor that is a direct member of
/// that body. null when the instruction is not under the body. Deeper nesting cannot use
/// `arm_idx_of` directly, but it still lives at one position of the suspend body, which
/// decides the suspend-side classification (before vs after the yield).
fn suspendBodyPos(
    survey: *const CfgSurvey,
    arm_idx_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    suspend_body: u32,
    inst: Air.Inst.Index,
) ?u32 {
    var current = inst;
    while (true) {
        const body_idx = survey.body_of.get(current) orelse return null;
        if (body_idx == suspend_body) return arm_idx_of.get(current);
        current = survey.bodies.items[body_idx].owner orelse return null;
    }
}

/// Members of a survey body, read back from its owner's payload. The dispatch mirrors
/// walkBody's registration (one place per slot shape). The main body has no owner (callers
/// hold its slice themselves); null = slot not tabled or payload not understood.
/// Returned as an offset handle: the caller reads through get, so later appends cannot
/// dangle it.
fn surveyBodyMembers(sema: *const Sema, survey: *const CfgSurvey, body_id: u32) ?BodyRef {
    const info = survey.bodies.items[body_id];
    const owner = info.owner orelse return null;
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    switch (info.slot) {
        .block_body, .loop_body => {
            const block_extra = view.extraData(Air.Block, datas[@intFromEnum(owner)].ty_pl.payload);
            return borrowBody(sema, block_extra.end, block_extra.data.body_len);
        },
        .then_body, .else_body => {
            const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(owner)].pl_op.payload);
            if (info.slot == .then_body)
                return borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            return borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
        },
        .try_body => {
            const try_extra = view.extraData(Air.Try, datas[@intFromEnum(owner)].pl_op.payload);
            return borrowBody(sema, try_extra.end, try_extra.data.body_len);
        },
        .inline_body => {
            const inline_extra = view.extraData(Air.DbgInlineBlock, datas[@intFromEnum(owner)].ty_pl.payload);
            return borrowBody(sema, inline_extra.end, inline_extra.data.body_len);
        },
        .case_body, .switch_else => {
            // Case slices come from the upstream iterator (borrowed from the view's extra
            // snapshot): convert to an offset handle at the borrow point, before any append
            // can move the backing store. Iteration itself only reads.
            const unwrapped_switch = view.unwrapSwitch(owner);
            var case_iter = unwrapped_switch.iterateCases();
            if (info.slot == .switch_else) {
                while (case_iter.next()) |_| {}
                return bodyRefOf(sema, case_iter.elseBody());
            }
            while (case_iter.next()) |switch_case| {
                if (switch_case.idx == info.aux_data) return bodyRefOf(sema, switch_case.body);
            }
            return null;
        },
        .main => return null,
    }
}

/// One body on a suspend's ancestor chain, together with the container member through which
/// the chain descends into the suspend. The resume road re-enters inside that container (via
/// the resume label), so it skips the members before the container: they run on the entry road
/// only, and anything they define is stale afterwards. The members after the container do run
/// on the resume road (the suspend body's tail branches to the container's end). The loop body
/// is the same shape plus a back edge, whose re-entry point is likewise past the skip.
const ResumeRegion = struct {
    body: u32, // Survey body id of the ancestor body
    container: Air.Inst.Index, // Member the chain descends through (materialization point)
    container_pos: u32, // Position of the container member the chain descends through
    idx_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32), // member -> position in the body
    skip_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty, // prefix defs (slot candidates)

    fn deinit(self: *ResumeRegion, gpa: std.mem.Allocator) void {
        self.idx_of.deinit(gpa);
        self.skip_defs.deinit(gpa);
    }

    /// Position of the instruction on this region's resume side (strictly after the
    /// container), or null when it is outside the body or not past the container.
    /// Deeper members project through their outermost ancestor that is a direct member,
    /// the same way suspendBodyPos projects into the suspend body.
    fn resumePos(self: *const ResumeRegion, survey: *const CfgSurvey, inst: Air.Inst.Index) ?u32 {
        var current = inst;
        while (true) {
            const body_idx = survey.body_of.get(current) orelse return null;
            if (body_idx == self.body) {
                const pos = self.idx_of.get(current) orelse return null;
                return if (pos > self.container_pos) pos else null;
            }
            current = survey.bodies.items[body_idx].owner orelse return null;
        }
    }
};

/// First collected region whose resume side contains the instruction, or null when none
/// does. The index matters: every region owns its own materialization point.
fn resumeRegionOf(
    regions: []const ResumeRegion,
    survey: *const CfgSurvey,
    inst: Air.Inst.Index,
) ?usize {
    for (regions, 0..) |*region, k| {
        if (region.resumePos(survey, inst) != null) return k;
    }
    return null;
}

/// Materialization table of one region: the skipped-prefix defs whose values cross, and the
/// outside users taking the hoisted load (a def appears once per list; users are rows).
const RegionPatch = struct {
    body: u32,
    container: Air.Inst.Index,
    stores: std.ArrayListUnmanaged(Air.Inst.Index) = .empty, // defs; stored after themselves
    load_users: std.ArrayListUnmanaged(ZRegionLoad) = .empty,

    fn deinit(self: *RegionPatch, gpa: std.mem.Allocator) void {
        self.stores.deinit(gpa);
        self.load_users.deinit(gpa);
    }
};
const ZRegionLoad = struct { def: Air.Inst.Index, user: Air.Inst.Index };

/// Find the patch of one region (body + container), creating it on first crossing.
fn regionPatchOf(
    patches: *std.ArrayListUnmanaged(RegionPatch),
    gpa: std.mem.Allocator,
    region: *const ResumeRegion,
) Zcu.SemaError!*RegionPatch {
    for (patches.items) |*patch| {
        if (patch.body == region.body and patch.container == region.container) return patch;
    }
    try patches.append(gpa, .{ .body = region.body, .container = region.container });
    return &patches.items[patches.items.len - 1];
}

/// Record the def's store row in the region's patch (once; both roads read the slot).
fn recordRegionStore(
    patches: *std.ArrayListUnmanaged(RegionPatch),
    gpa: std.mem.Allocator,
    region: *const ResumeRegion,
    def: Air.Inst.Index,
) Zcu.SemaError!void {
    const patch = try regionPatchOf(patches, gpa, region);
    for (patch.stores.items) |stored| {
        if (stored == def) return;
    }
    try patch.stores.append(gpa, def);
}

/// Record one outside crossing: the def joins the region's store list and the use joins its
/// def's load rows.
fn recordRegionCrossing(
    patches: *std.ArrayListUnmanaged(RegionPatch),
    gpa: std.mem.Allocator,
    region: *const ResumeRegion,
    def: Air.Inst.Index,
    user: Air.Inst.Index,
) Zcu.SemaError!void {
    try recordRegionStore(patches, gpa, region, def);
    const patch = try regionPatchOf(patches, gpa, region);
    try patch.load_users.append(gpa, .{ .def = def, .user = user });
}

/// Collect a region for every body on the suspend's ancestor chain, plus the defs of their
/// skipped prefixes (frame-slot candidates). The walk climbs from the suspend's body through
/// body_of; the instruction climbed through is the container the chain descends via, which
/// fixes each body's prefix/post split. The suspend's own body never forms a region: the arm
/// snapshot already covers its prefix (arm_insts is that body). false = shape not understood
/// (caller rejects).
fn collectResumeRegions(
    sema: *const Sema,
    survey: *const CfgSurvey,
    yield_body: u32,
    regions: *std.ArrayListUnmanaged(ResumeRegion),
    gpa: std.mem.Allocator,
) Zcu.SemaError!bool {
    const tags = sema.air_instructions.items(.tag);
    var child_body = yield_body;
    var hops: u32 = 0;
    while (hops <= 64) : (hops += 1) {
        const child = survey.bodies.items[child_body];
        const container = child.owner orelse return true; // climbed to the main body
        const parent_body = survey.body_of.get(container) orelse return true;
        child_body = parent_body;
        // The main body's own prefix defs are the top-level candidate table, and its
        // post-container users are top-level merge points: no region needed.
        if (survey.bodies.items[parent_body].slot == .main) continue;
        const members = surveyBodyMembers(sema, survey, parent_body) orelse return false;
        var scan = members.cursor();
        var container_pos: ?u32 = null;
        while (scan.next()) |member| {
            if (member == container) container_pos = scan.pos - 1;
        }
        const split = container_pos orelse return false; // the chain descends through this body
        var region = ResumeRegion{
            .body = parent_body,
            .container = container,
            .container_pos = split,
            .idx_of = .empty,
        };
        errdefer region.deinit(gpa);
        var index_scan = members.cursor();
        while (index_scan.next()) |member| try region.idx_of.put(gpa, member, index_scan.pos - 1);
        var prefix_scan = members.range(0, split);
        while (prefix_scan.next()) |prefix_def| {
            if (isSegTop(tags[@intFromEnum(prefix_def)])) continue;
            if (tags[@intFromEnum(prefix_def)] == .alloc) continue; // var framing, not an SSA def
            try region.skip_defs.append(gpa, prefix_def);
        }
        try regions.append(gpa, region);
    }
    return false;
}

// ==== Part 4: todo + leaf narrow gate ====
/// plant-label: classified TODO lines (explicitly reject before mutating; return false
/// for the caller to return directly). Slice ownership (single mapping point, so call
/// sites need no per-line notes):
/// - `plant-empty/mixed-nyi` = permanently rejected semantics (empty fn / yield+zcall
///   mixing, already rejected by Sema; defense in depth here);
/// - `plant-nested-*/plant-arm-*/plant-orphan/plant-resume_id/plant-ret-*/plant-slot/
///   plant-load/plant-switch-loop/plant-yield-mismatch`
///   = leaf survey firewall family (unknown shapes explicitly rejected, permanently
///   resident; green probes never trigger, the matrix is the proof);
/// - `plant-nested-spill/yieldval-merge/scalar/void/noret-nyi` = leaf value-flow boundary
///   (new shapes rejected first, admitted later; owned by leaf slices);
/// - the comp side (lowerCompPlant/lowerCompLoop) never uses todo; gates always
///   reject with `return false`.
fn todo(cond: ?Air.Inst.Index, reason: []const u8) bool {
    if (cond) |cond_inst| {
        log.debug("cfg split: TODO {s} cond=%{}", .{ reason, @intFromEnum(cond_inst) });
    } else {
        log.debug("cfg split: TODO {s} (no-cond)", .{reason});
    }
    return false;
}

/// leaf value narrow gate (front gate of the final shape). Straight-line body criterion,
/// item-for-item isomorphic with the downstream edge classifier: void across suspend ->
/// admit (void_users rewrite); z_yield value across suspend -> skip noreturn/zero-width,
/// admit the rest (ResumeArg may be any type with bit width); other values across
/// suspend -> skip noreturn, admit any value with a runtime representation -- scalars and
/// aggregates alike, because the frame slot takes the spilled value's own type and the
/// store/load materialization is a generic memory operation (no per-shape slot code exists
/// to get wrong); Walker unknown shape (!ok)
/// -> abstain (downstream falls back to skip); off-body use points / TOP uses -> skip
/// (same as downstream). Equivalence: this gate SKIP ==> downstream must SKIP the same
/// edge (a strictly-intervening yield implies different chunks); this gate admit =
/// changes no behavior, so the matrix cannot change. Cross-suspend judgment is
/// dominance/CFG-based, not textual order (the value rules are final).
fn leafNarrowGate(
    pt: Zcu.PerThread,
    sema: *Sema,
    survey: *const CfgSurvey,
    orig_body: []const Air.Inst.Index,
    pos_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    yields: []const u32,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const tags = sema.air_instructions.items(.tag);
    const view = airViewOf(sema);
    var walker = RefWalker{ .sema = sema };
    const inst_count: u32 = @intCast(sema.air_instructions.len);
    for (orig_body) |def| {
        const def_tag = tags[@intFromEnum(def)];
        if (isSegTop(def_tag)) continue;
        // plant var framing: alloc will become a frame slot pointer (no cross-suspend
        // value semantics), so the narrow gate does not apply.
        if (def_tag == .alloc) continue;
        // Nested position projection (the old caliber panics/TODOs on missing keys;
        // values are identical for straight-line bodies after projection).
        const def_pos = outerTopPos(survey, pos_of, def) orelse return true;
        for (0..inst_count) |user_idx| {
            const user: Air.Inst.Index = @enumFromInt(user_idx);
            if (user == def) continue;
            // Abandoned instruction slots (Sema's append-only table keeps superseded
            // indices alive with stale Data) are not body members; visiting one reads
            // undefined payload and can fabricate a reference to `def`.
            if (!survey.isLive(user)) continue;
            const result = try walker.visit(user, .{ .find = def });
            if (!result.ok) continue; // Unknown shapes abstain; downstream falls back to skip.
            if (!result.found) continue;
            const user_pos = outerTopPos(survey, pos_of, user) orelse return true;
            if (isSegTop(tags[@intFromEnum(user)])) return true;
            // Cross-suspend: a z_yield strictly between def/user (implies different chunks).
            const lo = @min(def_pos, user_pos);
            const hi = @max(def_pos, user_pos);
            var cross = false;
            for (yields) |yield_pos| {
                if (yield_pos > lo and yield_pos < hi) {
                    cross = true;
                    break;
                }
            }
            if (!cross) continue;
            const def_ty = view.typeOfIndex(def, ip);
            if (def_ty.toIntern() == .void_type) continue;
            if (def_ty.toIntern() == .noreturn_type) return true;
            if (def_tag == .z_yield) {
                // Zero-width ResumeArg takes the same road as with-width ones (zero-size
                // frame slots pass through); the narrow gate admits.
                continue;
            }
            // Admit pointers across suspend (plant var framing flat-scans every alloc;
            // at gate time every Sema pointer is permanently frame-stable (alloc -> frame /
            // .arg / constants, no stack residue possible) -> downstream may store directly
            // into generic spill slots).
            switch (def_ty.zigTypeTag(zcu)) {
                .int, .float, .comptime_int, .comptime_float, .bool, .@"enum", .error_set, .pointer => {},
                .optional, .@"union", .@"struct", .array, .vector => {},
                else => return true,
            }
        }
    }
    return false;
}

// ==== Part 5: plant materials + loop recognizers (ZLoopSite/...) ====
/// Rewrite a straight-line leaf (returns void). Move user params into the frame +
/// rewrite uses. Map z_task in place. Spill values across yield (scalars land in frame
/// slots). Return true on success; false on shape mismatch (the caller skips; leftover
/// markers preserve the baseline).
/// plant edge struct (def->user across suspend; user_segment = the use point's true
/// segment number: straight-line number / survey number).
const SpillEdge = struct { def: Air.Inst.Index, user: Air.Inst.Index, user_segment: u32 };
/// plant material pair (slot pointer + value; one each for store/load).
const ZPlantMat = struct { slot_ptr: Air.Inst.Index, value: Air.Inst.Index };
/// plant use-point key ((user,def) -> currently-loaded load; merge / resume head each keep
/// one table; multiple cross-segment edges of the same def stay each exact).
const ZUseKey = struct { user: Air.Inst.Index, def: Air.Inst.Index };
/// plant yield-value materialization input (inside resume head: Task.state.resuming payload ->
/// currently-loaded frame slot; void suspends pass null - resume head takes no extra action,
/// behavior identical word-for-word with the old void path).
/// def = this R's z_yield; task = hidden task_arg;
/// task_ty = the true Task type (registered in z_fn_task_types; the hidden param erases to
/// *anyopaque which is unusable, see the cancelPtr isomorphism).
const ZYieldMat = struct { def: Air.Inst.Index, task: Air.Inst.Ref, task_ty: Type };
/// Loop-suspend core: locating snapshot of the single suspend point inside a loop body
/// (the gate's sole source of truth, produced read-only with zero mutation). Ancestor
/// chain: wrap (top-level block) -> loop body -> cond fork -> marker inside the suspend
/// arm (arm shape); or wrap -> direct marker in the loop body (body shape; whiletrue:
/// leading early-exit block + z_call + tail code + repeat). Assembly touches only the
/// suspend arm body / loop body; the loop skeleton (block/loop/repeat) stays as-is.
/// var frame slots: loop-carried vars (top-level allocs, registered the same way as
/// leaf `plant var framing`) ride along with this snapshot (alloc_defs copied owned;
/// consumed by frame layout after the gate, see lowerCompLoop step one). Arm snapshot:
/// the suspend arm body copied owned (arm_owned; assembly reuses it to skip re-locating,
/// isomorphic with leaf znest). Slot types take the pointee (`T` value type, isomorphic
/// with leaf line 1092 `a_ty.toIntern()`; an alloc instruction's Data.ty is the `*T`
/// pointer type while the frame stores value slots - never store the whole pointer
/// directly, it breaks at port time).
const ZLoopSite = struct {
    wrap: Air.Inst.Index,
    loop_body: Air.Inst.Index,
    cond: Air.Inst.Index,
    then_arm: bool, // The arm holding the suspend point (false = else arm; both arms admitted;
    // always true for the body shape)
    body_line: bool, // true = loop-body-direct shape (whiletrue; the suspend body is the
    // loop body, cond is the leading early-exit block)
    arm_len: usize, // Original suspend-arm length (splice position accounting check)
    marker_pos: usize, // Marker position inside the suspend arm (dual-placement split point)
    marker: Air.Inst.Index, // The z_call marker
    inner: Air.Inst.Index, // The marker trailing's inner native call
    callee_ref: Air.Inst.Ref,
    callee_func_idx: InternPool.Index,
    args: std.ArrayListUnmanaged(Air.Inst.Ref),
    ptypes: std.ArrayListUnmanaged(InternPool.Index),
    child_ty: Type,
    child_r_ty: Type,
    alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index),
    alloc_tys: std.ArrayListUnmanaged(Type),
    arm_owned: std.ArrayListUnmanaged(Air.Inst.Index),
    arm_hints: Air.CondBr.BranchHints,
    // Resume-road crossing values: head-defined defs used at/after the marker (call
    // args, arm tail, nested blocks). The head is skipped on the resume road, so each
    // crossing gets a frame slot (appended at the frame-construction tail): stored at
    // head end, reloaded in the R1 zone, uses rewritten to the reload. Empty for all
    // pre-crossing shapes (their heads are dbg-only). Types are snapshotted by prepare
    // (survey stays free of type queries).
    cross_defs: std.ArrayListUnmanaged(Air.Inst.Index),
    cross_tys: std.ArrayListUnmanaged(Type),
    // Loop-body code around the cond block (for-desugar shape: the index load before it,
    // the increment after). Owned copies, consumed by the gate and the assembly after
    // appends have reallocated the borrowed loop-body slice; empty for plain while
    // shapes (empty pre-code/post-code).
    pre_body: std.ArrayListUnmanaged(Air.Inst.Index),
    post_body: std.ArrayListUnmanaged(Air.Inst.Index),
    // cond-bit consumer station (bnd-while-cond: cond computation contains a suspend
    // station whose value feeds the cond_br condition bit directly).
    // cond_site=false = purely computed cond (untouched); true = exactly one z_call
    // inside the cond block, with the cond_br operand pointing at its marker. Station
    // assembly is isomorphic with body stations (setup + fresh child per round);
    // the done-continuation (CONT_c) takes a bool into cond_br; the loop gate fills in
    // callee/args/child_ty.
    cond_site: bool,
    cond_marker_pos: usize, // Marker position inside the cond block body (splice split point)
    cond_marker: Air.Inst.Index,
    cond_inner: Air.Inst.Index,
    cond_callee_ref: Air.Inst.Ref,
    cond_callee_func_idx: InternPool.Index,
    cond_args: std.ArrayListUnmanaged(Air.Inst.Ref),
    cond_ptypes: std.ArrayListUnmanaged(InternPool.Index),
    cond_child_ty: Type,
    cond_child_r_ty: Type,
};
/// Locate the loop suspend point (the gate's sole source of truth, produced read-only
/// with zero mutation; null on failure). Recognized shapes: top level = passthrough
/// (arg/dbg/alloc/store_safe) + single loop container + tail ret; container = single
/// block wrapping a single loop; loop body = single block (cond computation block) +
/// trailing repeat; arm shape: the body block must end with cond_br (the loop condition),
/// the suspend arm = a single z_call in either the then or else arm; body shape
/// (whiletrue): body = [leading early-exit block (single cond inside, both arms br, one
/// arm exits the wrap), single z_call, tail code, repeat]. Assembly touches only the
/// suspend arm body; the loop skeleton (block/loop/repeat) stays as-is.
/// Loop container frame (shared by both shapes: arm / body-direct; read-only, zero
/// mutation). Top level = passthrough + single block wrapping a single loop + tail ret;
/// the loop body must end with repeat. Arm-shape loop body = [single block, repeat];
/// body-shape loop body = [leading block, z_call, tail code, repeat] laid flat.
const ZLoopFrame = struct {
    wrap: Air.Inst.Index,
    loop_inst: Air.Inst.Index,
    // Offset handle, not a slice: the frame is built in decode and read afterwards, and only
    // the handle survives an append in between. Read through get at each use site.
    loop_body: BodyRef,
};
/// Recognize the container (front section shared by both shapes; null on failure).
fn loopFrameOf(
    sema: *const Sema,
    main_body: []const Air.Inst.Index,
) ?ZLoopFrame {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    const wrap: ?Air.Inst.Index = blk: {
        var wrap_candidate: ?Air.Inst.Index = null;
        for (main_body) |body_member| {
            switch (tags[@intFromEnum(body_member)]) {
                .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index,
                .alloc, .store, .store_safe,
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline,
                .ret, .ret_safe,
                // Admit tail loads (post-loop value return, e.g. return i; the main scan
                // collects pre_code + the dominance gate registers spills with full
                // downstream coverage, so the locator sets no bar).
                .load,
                => {},
                .block => {
                    if (wrap_candidate != null) break :blk null;
                    wrap_candidate = body_member;
                },
                else => break :blk null,
            }
        }
        break :blk wrap_candidate;
    };
    const wrap_block = wrap orelse return null;
    // Container = single block wrapping a single loop (the wrap body is only indexed
    // immediately; body_len read live).
    const wrap_pay = datas[@intFromEnum(wrap_block)].ty_pl.payload;
    const wrap_extra = view.extraData(Air.Block, wrap_pay);
    if (wrap_extra.data.body_len != 1) return null;
    const wrap_body = borrowBody(sema, wrap_extra.end, wrap_extra.data.body_len);
    const loop_inst = wrap_body.at(0);
    if (tags[@intFromEnum(loop_inst)] != .loop) return null;
    // The loop body must end with repeat (shared by both shapes; the arm shape
    // additionally requires [single block, repeat], see the arm branch).
    const loop_extra = view.extraData(Air.Block, datas[@intFromEnum(loop_inst)].ty_pl.payload);
    if (loop_extra.data.body_len == 0) return null;
    const loop_body = borrowBody(sema, loop_extra.end, loop_extra.data.body_len);
    if (tags[@intFromEnum(loop_body.at(loop_body.len - 1))] != .repeat) return null;
    return .{
        .wrap = wrap_block,
        .loop_inst = loop_inst,
        .loop_body = loop_body,
    };
}
fn loopSiteOf(
    sema: *const Sema,
    main_body: []const Air.Inst.Index,
) ?ZLoopSite {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    const loop_frame = loopFrameOf(sema, main_body) orelse return null;
    const wrap_block = loop_frame.wrap;
    // Body-direct shape owns the flat layout (the suspend station is a direct loop-body
    // member); its leading early-exit block would otherwise read as an arm cond block, so
    // dispatch on the direct z_call and keep the two shapes mutually exclusive.
    var direct_scan = loop_frame.loop_body.cursor();
    while (direct_scan.next()) |member| {
        if (tags[@intFromEnum(member)] == .@"z_call") return loopBodySiteOf(sema, loop_frame);
    }
    // Arm shape: loop body = [loop-body pre-code*, cond block, loop-body post-code*,
    // repeat]. A plain while has empty pre/post; the for desugar hoists the index load
    // before the cond block and the increment after it. Locate the single block member
    // (the cond block; it must end with cond_br - Sema cond evaluates + forks, leading
    // dbg/load/cmp all admitted, zero enumeration), the surrounding members are loop-body
    // code recomputed every round: recomputable data before, plus the increment store
    // after. Other shapes -> null.
    const body_pos: usize = blk: {
        var found: ?usize = null;
        var block_scan = loop_frame.loop_body.range(0, loop_frame.loop_body.len - 1);
        while (block_scan.next()) |member| {
            if (tags[@intFromEnum(member)] != .block) continue;
            if (found != null) return null; // Multi-block -> other shapes
            found = block_scan.pos - 1;
        }
        break :blk found orelse return null;
    };
    const body_block = loop_frame.loop_body.at(body_pos);
    // Loop-body code around the cond block: recomputable data (loopArmDataOk already
    // admits dbg decorations) plus the increment store after it.
    var pre_scan = loop_frame.loop_body.range(0, body_pos);
    while (pre_scan.next()) |member| {
        if (!loopArmDataOk(tags[@intFromEnum(member)])) return null;
    }
    var post_scan = loop_frame.loop_body.range(body_pos + 1, loop_frame.loop_body.len - 1);
    while (post_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (loopArmDataOk(tag) or tag == .store or tag == .store_safe) continue;
        return null;
    }
    const body_extra = view.extraData(Air.Block, datas[@intFromEnum(body_block)].ty_pl.payload);
    if (body_extra.data.body_len == 0) return null;
    const block_body = borrowBody(sema, body_extra.end, body_extra.data.body_len);
    // The body block must end with cond_br (Sema cond evaluates + forks; leading
    // dbg/load/cmp all admitted, zero enumeration).
    const cond = block_body.at(block_body.len - 1);
    if (tags[@intFromEnum(cond)] != .cond_br) return null;
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_arm_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_arm_body = borrowBody(
        sema,
        cond_extra.end + cond_extra.data.then_body_len,
        cond_extra.data.else_body_len,
    );
    // While shape: then arm suspends + else arm exits the loop (exclusive: the suspend
    // arm is always then, else is br-out-of-block). The pillar admits only this shape
    // (whiletrue takes the other shape); other shapes -> null.
    // cond-bit consumption: exactly one z_call inside the cond block before cond_br
    // (the cond station), with the cond_br operand pointing at its marker (the bool
    // feeds the condition bit directly); only dbg admitted between marker and cond_br;
    // No cond station -> pure cond computation as-is (cond_site=false).
    var station_pos: ?usize = null;
    var station_scan = block_body.range(0, block_body.len - 1);
    while (station_scan.next()) |member| {
        const k = station_scan.pos - 1;
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (tag == .@"z_call") {
            if (station_pos != null) return null;
            station_pos = k;
            continue;
        }
        if (station_pos == null) {
            // Before the cond station: pure cond computation admitted (isomorphic with
            // the pure-cond shape: leading load/cmp).
            if (compPureData(tag) or tag == .load or tag == .store or tag == .store_safe) continue;
        }
        // Only dbg admitted in the post-station remainder (assembly lands after CONT_c,
        // before cond_br).
        return null;
    }
    var cond_marker: Air.Inst.Index = undefined;
    var cond_inner: Air.Inst.Index = undefined;
    const cond_site = if (station_pos) |station_idx| blk: {
        cond_marker = block_body.at(station_idx);
        // The cond bit points at the cond station marker (the operand lives in
        // data.pl_op; the extra record has no such field).
        if (datas[@intFromEnum(cond)].pl_op.operand.toIndexAllowNone()) |op_idx| {
            if (op_idx != cond_marker) return null;
        } else return null;
        const cmp_extra = datas[@intFromEnum(cond_marker)].ty_pl.payload;
        cond_inner = @enumFromInt(sema.air_extra.items[cmp_extra + 1]);
        if (tags[@intFromEnum(cond_inner)] != .call) return null;
        // Post-cond-station remainder (after marker, before cond_br) admits only dbg
        // (assembly lands after CONT_c).
        var station_post_scan = block_body.range(station_idx + 1, block_body.len - 1);
        while (station_post_scan.next()) |member| {
            const tag = tags[@intFromEnum(member)];
            if (!isDbgDecoration(tag)) return null;
        }
        break :blk true;
    } else false;
    // Diagnostics (graded locate failures: the only log inside the gate; a failure
    // tells which grade; zero production impact).
    var arm_call_pos: ?usize = null;
    var arm_scan = then_arm_body.cursor();
    while (arm_scan.next()) |member| {
        if (tags[@intFromEnum(member)] == .@"z_call") {
            if (arm_call_pos != null) return null;
            arm_call_pos = arm_scan.pos - 1;
        }
    }
    const arm_call_idx = arm_call_pos orelse return null;
    var else_scan = else_arm_body.cursor();
    while (else_scan.next()) |member| {
        if (tags[@intFromEnum(member)] == .@"z_call") return null;
    }
    if (tags[@intFromEnum(else_arm_body.at(else_arm_body.len - 1))] != .br) return null;
    const marker = then_arm_body.at(arm_call_idx);
    const marker_payload = datas[@intFromEnum(marker)].ty_pl.payload;
    const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[marker_payload + 1]);
    if (tags[@intFromEnum(inner)] != .call) return null;
    // Arm snapshot copied owned (isomorphic with leaf znest: extra is read-only borrowed
    // and dangles across append-era reallocation; assembly reuses it to skip re-locating,
    // no drift). Hints snapshotted in sync (kept for write-back, isomorphic with
    // writeBodyAt).
    var arm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer arm_owned.deinit(sema.gpa);
    arm_owned.appendSlice(sema.gpa, then_arm_body.get()) catch return null;
    // var frame slots: register every top-level alloc (isomorphic with leaf `plant var
    // framing`: void slots explicitly rejected, other shapes null). Copied owned
    // (consumed by frame layout after the gate; no append-era borrow-stability, copies
    // guard against later dangling). Slot types = pointee value types (isomorphic with
    // leaf line 1092; the frame stores value slots, rewrites pass through slot pointers).
    var alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer alloc_defs.deinit(sema.gpa);
    var alloc_tys: std.ArrayListUnmanaged(Type) = .empty;
    errdefer alloc_tys.deinit(sema.gpa);
    collectBodyAllocs(sema, &alloc_defs, sema.gpa) catch return null;
    for (alloc_defs.items) |alloc_inst| {
        const alloc_ty: Type = dataOf(sema, alloc_inst).ty.childType(sema.pt.zcu);
        if (alloc_ty.toIntern() == .void_type) return null;
        alloc_tys.append(sema.gpa, alloc_ty) catch return null;
    }
    // Owned copies of the loop-body pre/post code (assembly inserts crossing stores and
    // rewrites post uses after appends reallocated the borrowed loop-body slice). Copied
    // only here, at the end: no rejection path above may leak scratch.
    var pre_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    pre_body.appendSlice(sema.gpa, loop_frame.loop_body.get()[0..body_pos]) catch return null;
    var post_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    post_body.appendSlice(sema.gpa, loop_frame.loop_body.get()[body_pos + 1 .. loop_frame.loop_body.len - 1]) catch {
        pre_body.deinit(sema.gpa);
        return null;
    };
    return .{
        .wrap = wrap_block,
        .loop_body = body_block,
        .cond = cond,
        .then_arm = true,
        .arm_len = then_arm_body.len,
        .marker_pos = arm_call_idx,
        .marker = marker,
        .inner = inner,
        .callee_ref = undefined,
        .callee_func_idx = undefined,
        .args = .empty,
        .ptypes = .empty,
        .child_ty = undefined,
        .child_r_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType(),
        .alloc_defs = alloc_defs,
        .alloc_tys = alloc_tys,
        .arm_owned = arm_owned,
        .arm_hints = cond_extra.data.branch_hints,
        .cross_defs = .empty,
        .cross_tys = .empty,
        .pre_body = pre_body,
        .post_body = post_body,
        .body_line = false,
        .cond_site = cond_site,
        .cond_marker_pos = if (cond_site) station_pos.? else 0,
        .cond_marker = cond_marker,
        .cond_inner = cond_inner,
        .cond_callee_ref = undefined,
        .cond_callee_func_idx = undefined,
        .cond_args = .empty,
        .cond_ptypes = .empty,
        .cond_child_ty = undefined,
        .cond_child_r_ty = if (cond_site) datas[@intFromEnum(cond_marker)].ty_pl.ty.toType() else undefined,
    };
}
/// Locate the body-direct shape (whiletrue; read-only, zero mutation; null on failure).
/// Body = loop payload laid flat: [leading early-exit block (exactly one block before
/// the marker, single cond inside, single br per arm, one arm exits the wrap = break,
/// the other returns to its own block = continue), single z_call, tail code
/// (load/store/add/pure/dbg), repeat]. The leading cond recomputes every round so it
/// dominates naturally; no value gate needed; break-out-of-wrap lands after the wrap =
/// the DONE road, zero rewriting. Bare while(true) with no leading block (EXIT-idle
/// "yield forever" semantics) is another shape, deferred until admitted.
fn loopBodySiteOf(sema: *const Sema, loop_frame: ZLoopFrame) ?ZLoopSite {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    // Direct single z_call in the body (the two shapes are mutually exclusive: an
    // arm-shape loop body starts with a block, so no direct z_call can be mistaken).
    var arm_call_pos: ?usize = null;
    var call_scan = loop_frame.loop_body.cursor();
    while (call_scan.next()) |member| {
        if (tags[@intFromEnum(member)] == .@"z_call") {
            if (arm_call_pos != null) return null;
            arm_call_pos = call_scan.pos - 1;
        }
    }
    const arm_call_idx = arm_call_pos orelse return null;
    // Before the marker: exactly one leading block besides dbg.
    var leading_block: ?Air.Inst.Index = null;
    var lead_scan = loop_frame.loop_body.range(0, arm_call_idx);
    while (lead_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (tag != .block or leading_block != null) return null;
        leading_block = member;
    }
    const pre_block = leading_block orelse return null;
    // Leading block = single-cond early exit: body ends with cond_br, single br per
    // arm, one arm exits the wrap, one returns to its own block.
    const pre_extra = view.extraData(Air.Block, datas[@intFromEnum(pre_block)].ty_pl.payload);
    if (pre_extra.data.body_len == 0) return null;
    const pre_body = borrowBody(sema, pre_extra.end, pre_extra.data.body_len);
    const early_cond = pre_body.at(pre_body.len - 1);
    if (tags[@intFromEnum(early_cond)] != .cond_br) return null;
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(early_cond)].pl_op.payload);
    if (cond_extra.data.then_body_len != 1 or cond_extra.data.else_body_len != 1) return null;
    const then_body = borrowBody(sema, cond_extra.end, 1);
    const else_body = borrowBody(sema, cond_extra.end + 1, 1);
    if (tags[@intFromEnum(then_body.at(0))] != .br or tags[@intFromEnum(else_body.at(0))] != .br) return null;
    const then_target = datas[@intFromEnum(then_body.at(0))].br.block_inst;
    const else_target = datas[@intFromEnum(else_body.at(0))].br.block_inst;
    const breaks_out = (then_target == loop_frame.wrap and else_target == pre_block) or (else_target == loop_frame.wrap and then_target == pre_block);
    if (!breaks_out) return null;
    // After the marker (before repeat): tail-code discipline (k+=1 class;
    // call/block/br -> other shapes).
    var tail_scan = loop_frame.loop_body.range(arm_call_idx + 1, loop_frame.loop_body.len - 1);
    while (tail_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (tag == .load or tag == .store or tag == .store_safe) continue;
        if (compPureData(tag)) continue;
        return null;
    }
    const marker = loop_frame.loop_body.at(arm_call_idx);
    const marker_payload = datas[@intFromEnum(marker)].ty_pl.payload;
    const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[marker_payload + 1]);
    if (tags[@intFromEnum(inner)] != .call) return null;
    // Body snapshot copied owned (reused by assembly, no re-locating; reallocation-safe).
    var arm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer arm_owned.deinit(sema.gpa);
    arm_owned.appendSlice(sema.gpa, loop_frame.loop_body.get()) catch return null;
    // var frame slot registration (isomorphic copy of the arm-shape tail;
    // TODO: converge the three copies).
    var alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer alloc_defs.deinit(sema.gpa);
    var alloc_tys: std.ArrayListUnmanaged(Type) = .empty;
    errdefer alloc_tys.deinit(sema.gpa);
    collectBodyAllocs(sema, &alloc_defs, sema.gpa) catch return null;
    for (alloc_defs.items) |alloc_inst| {
        const alloc_ty: Type = dataOf(sema, alloc_inst).ty.childType(sema.pt.zcu);
        if (alloc_ty.toIntern() == .void_type) return null;
        alloc_tys.append(sema.gpa, alloc_ty) catch return null;
    }
    return .{
        .wrap = loop_frame.wrap,
        .loop_body = loop_frame.loop_inst, // Body shape: the write-back target is the loop payload
        // (loop body laid flat, no body block)
        .cond = early_cond, // Leading early-exit cond (for reference; assembly leaves it alone)
        .then_arm = true,
        .arm_len = loop_frame.loop_body.len,
        .marker_pos = arm_call_idx,
        .marker = marker,
        .inner = inner,
        .callee_ref = undefined,
        .callee_func_idx = undefined,
        .args = .empty,
        .ptypes = .empty,
        .child_ty = undefined,
        .child_r_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType(),
        .alloc_defs = alloc_defs,
        .alloc_tys = alloc_tys,
        .arm_owned = arm_owned,
        .arm_hints = cond_extra.data.branch_hints,
        .cross_defs = .empty,
        .cross_tys = .empty,
        .pre_body = .empty,
        .post_body = .empty,
        .body_line = true,
        .cond_site = false,
        .cond_marker_pos = 0,
        .cond_marker = undefined,
        .cond_inner = undefined,
        .cond_callee_ref = undefined,
        .cond_callee_func_idx = undefined,
        .cond_args = .empty,
        .cond_ptypes = .empty,
        .cond_child_ty = undefined,
        .cond_child_r_ty = undefined,
    };
}
// ==== Part 6: switch recognizers + rewrite (ZSwitchSite/...) ====
/// comp switch-container arm site (bnd-switch-yield: single z_call per switch arm,
/// cross-segment uses). Shape: top level = exactly one block wrapping a single switch_br;
/// each arm body = [dbg*, exactly one z_call, br (carrying a void value) out of the
/// container]; the operand (routing value) dominates the prologue (params/constants -
/// fixed before the first drive, still steady-state after resume passes over).
const ZSwitchArmSite = struct {
    marker_pos: usize, // In-arm marker position (splice split point)
    marker: Air.Inst.Index,
    inner: Air.Inst.Index,
    callee_ref: Air.Inst.Ref,
    callee_func_idx: InternPool.Index,
    args: std.ArrayListUnmanaged(Air.Inst.Ref),
    ptypes: std.ArrayListUnmanaged(InternPool.Index),
    child_ty: Type,
    child_r_ty: Type,
    arm_owned: std.ArrayListUnmanaged(Air.Inst.Index), // Arm snapshot (reused by assembly;
    // no re-locating, no drift)
};
const ZSwitchSite = struct {
    wrap: Air.Inst.Index, // The container block
    switch_inst: Air.Inst.Index, // The switch_br
    arm_count: usize,
    arms: std.ArrayListUnmanaged(ZSwitchArmSite),
};
/// Locate the switch container (read-only, zero mutation; null on failure). The top-level
/// block body holds exactly one switch_br (other shapes -> null).
fn switchSiteOf(sema: *const Sema, main_body: []const Air.Inst.Index) Zcu.SemaError!?ZSwitchSite {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    var wrap: ?Air.Inst.Index = null;
    for (main_body) |body_member| {
        const tag = tags[@intFromEnum(body_member)];
        if (wrap == null) {
            // Before the container: only passthrough admitted (arg/dbg/save; zero
            // value-flow risk - resume never returns past the container).
            switch (tag) {
                .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => {},
                .block => {
                    wrap = body_member;
                },
                else => return null,
            }
        } else {
            // After the container: tail code (load/ret admitted; other shapes rejected -
            // tail code is linear with zero control flow).
            switch (tag) {
                .load, .ret, .ret_safe, .dbg_stmt, .dbg_empty_stmt => {},
                else => return null,
            }
        }
    }
    const wrap_block = wrap orelse return null;
    const extra_idx = datas[@intFromEnum(wrap_block)].ty_pl.payload;
    const wrap_extra = view.extraData(Air.Block, extra_idx);
    if (wrap_extra.data.body_len != 1) return null;
    const wrap_body = borrowBody(sema, wrap_extra.end, wrap_extra.data.body_len);
    const switch_inst = wrap_body.at(0);
    if (tags[@intFromEnum(switch_inst)] != .switch_br) return null;
    const unwrapped_switch = view.unwrapSwitch(switch_inst);
    var site = ZSwitchSite{ .wrap = wrap_block, .switch_inst = switch_inst, .arm_count = 0, .arms = .empty };
    errdefer {
        for (site.arms.items) |*arm_site| {
            arm_site.args.deinit(sema.gpa);
            arm_site.ptypes.deinit(sema.gpa);
            arm_site.arm_owned.deinit(sema.gpa);
        }
        site.arms.deinit(sema.gpa);
    }
    const gpa = sema.gpa;
    var case_iter = unwrapped_switch.iterateCases();
    while (case_iter.next()) |switch_case| {
        const case_body = switch_case.body;
        var arm_call_pos: ?usize = null;
        for (case_body[0 .. case_body.len - 1], 0..) |member, k| {
            const tag = tags[@intFromEnum(member)];
            if (isDbgDecoration(tag)) continue;
            if (tag != .@"z_call") return null;
            if (arm_call_pos != null) return null;
            arm_call_pos = k;
        }
        const arm_call_idx = arm_call_pos orelse return null;
        if (tags[@intFromEnum(case_body[case_body.len - 1])] != .br) return null; // Arms must end with br
        // (carrying a value out of the container)
        // The br target = the container block (exiting the block).
        const br_block = dataOf(sema, case_body[case_body.len - 1]).br.block_inst;
        if (br_block != wrap_block) return null;
        const marker = case_body[arm_call_idx];
        const marker_payload = datas[@intFromEnum(marker)].ty_pl.payload;
        const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[marker_payload + 1]);
        if (tags[@intFromEnum(inner)] != .call) return null;
        var arm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        arm_owned.appendSlice(gpa, case_body) catch return null;
        try site.arms.append(gpa, .{
            .marker_pos = arm_call_idx,
            .marker = marker,
            .inner = inner,
            .callee_ref = undefined,
            .callee_func_idx = undefined,
            .args = .empty,
            .ptypes = .empty,
            .child_ty = undefined,
            .child_r_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType(),
            .arm_owned = arm_owned,
        });
    }
    // The else arm is isomorphic (counted after cases; iterateCases' elseBody).
    const else_body = case_iter.elseBody();
    var else_call_pos: ?usize = null;
    for (else_body[0 .. else_body.len - 1], 0..) |member, k| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (tag != .@"z_call") return null;
        if (else_call_pos != null) return null;
        else_call_pos = k;
    }
    const else_call_idx = else_call_pos orelse return null;
    if (tags[@intFromEnum(else_body[else_body.len - 1])] != .br) return null;
    const else_br_block = dataOf(sema, else_body[else_body.len - 1]).br.block_inst;
    if (else_br_block != wrap_block) return null;
    const else_marker = else_body[else_call_idx];
    const else_marker_payload = datas[@intFromEnum(else_marker)].ty_pl.payload;
    const else_inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[else_marker_payload + 1]);
    if (tags[@intFromEnum(else_inner)] != .call) return null;
    var else_arm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    else_arm_owned.appendSlice(gpa, else_body) catch return null;
    try site.arms.append(gpa, .{
        .marker_pos = else_call_idx,
        .marker = else_marker,
        .inner = else_inner,
        .callee_ref = undefined,
        .callee_func_idx = undefined,
        .args = .empty,
        .ptypes = .empty,
        .child_ty = undefined,
        .child_r_ty = datas[@intFromEnum(else_marker)].ty_pl.ty.toType(),
        .arm_owned = else_arm_owned,
    });
    site.arm_count = site.arms.items.len;
    if (site.arm_count < 2) return null;
    return site;
}
/// Assemble a ZYieldMat (valid only with a valued yield + known task type; null when
/// either is missing, and resume head takes no action; task-type miss -> null -> resume head
/// materializes nothing -> plant-load-missing explicitly rejects, never silently
/// miscompiles).
fn yieldMatOf(
    yield_defs: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    task_ty_opt: ?Type,
    def: Air.Inst.Index,
    task: Air.Inst.Ref,
) ?ZYieldMat {
    if (!yield_defs.contains(def)) return null;
    const task_ty = task_ty_opt orelse return null;
    return .{ .def = def, .task = task, .task_ty = task_ty };
}
/// Snapshot a switch arm (target fixed by slot+aux_data: case_body -> the aux_data-th case body,
/// switch_else -> the else body; fully copied and detached. aux_data mismatch -> empty table;
/// downstream zypos checking explicitly rejects).
fn switchArm(
    sema: *Sema,
    owner: Air.Inst.Index,
    slot: CfgSurvey.Slot,
    aux_data: u32,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const view = airViewOf(sema);
    const unwrapped_switch = view.unwrapSwitch(owner);
    if (slot == .switch_else) {
        var case_iter = unwrapped_switch.iterateCases();
        while (case_iter.next()) |_| {}
        try out.appendSlice(gpa, bodyRefOf(sema, case_iter.elseBody()).get());
        return;
    }
    var case_iter = unwrapped_switch.iterateCases();
    while (case_iter.next()) |switch_case| {
        if (switch_case.idx == aux_data) {
            try out.appendSlice(gpa, bodyRefOf(sema, switch_case.body).get());
            return;
        }
    }
}
/// Write back a switch (rebuild the payload wholesale: operand/hints/each
/// case{items,ranges,body}/else carried over as-is, only the target arm takes new_arm.
/// Snapshot first to detach -> then append -> hang the payload last, guarding against
/// reallocation dangling; reserve full capacity up front (ensure before appendAssume,
/// discipline). aux_data mismatch -> equivalent rebuild, downstream checking explicitly rejects).
fn switchRewrite(
    sema: *Sema,
    owner: Air.Inst.Index,
    slot: CfgSurvey.Slot,
    aux_data: u32,
    new_arm: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const view = airViewOf(sema);
    const unwrapped_switch = view.unwrapSwitch(owner);
    const switch_operand = unwrapped_switch.operand;
    const case_count = unwrapped_switch.cases_len;
    // Flatten the snapshot (SwitchBr trailing layout: hints bag -> per case
    // {header+items+ranges+body} -> else).
    var flat: std.ArrayListUnmanaged(u32) = .empty;
    defer flat.deinit(gpa);
    // Same formula as unwrapSwitch (the divisor 10 is nonzero, so divCeil cannot fail).
    const branch_hint_bags = std.math.divCeil(usize, @as(usize, case_count) + 1, 10) catch gateFail("divCeil by 10 cannot fail");
    try flat.appendSlice(gpa, view.extra.items[unwrapped_switch.branch_hints_start..][0..branch_hint_bags]);
    var case_iter = unwrapped_switch.iterateCases();
    while (case_iter.next()) |switch_case| {
        const body: []const Air.Inst.Index = if (slot == .case_body and switch_case.idx == aux_data) new_arm else switch_case.body;
        try flat.appendSlice(gpa, &.{
            @as(u32, @intCast(switch_case.items.len)),
            @as(u32, @intCast(switch_case.ranges.len)),
            @as(u32, @intCast(body.len)),
        });
        try flat.appendSlice(gpa, @ptrCast(switch_case.items));
        try flat.appendSlice(gpa, @ptrCast(switch_case.ranges));
        try flat.appendSlice(gpa, @ptrCast(body));
    }
    const else_body: []const Air.Inst.Index = if (slot == .switch_else) new_arm else case_iter.elseBody();
    try flat.appendSlice(gpa, @ptrCast(else_body));
    const new_switch_extra = try sema.addExtra(Air.SwitchBr{
        .cases_len = case_count,
        .else_body_len = @as(u32, @intCast(else_body.len)),
    });
    try sema.air_extra.ensureUnusedCapacity(gpa, flat.items.len);
    sema.air_extra.appendSliceAssumeCapacity(flat.items);
    dataPtrOf(sema, owner).pl_op = .{
        .operand = switch_operand, .payload = new_switch_extra,
    };
}

/// Rebuild a cond_br payload for one arm (the other arm carried over untouched, branch
/// hints preserved). Mirrors switchRewrite: the carried arm is copied out first (appends
/// may reallocate air_extra), then both bodies are appended with the full capacity reserved
/// up front. new_arm must be caller-owned, never a slice into air_extra.
fn condRewrite(
    sema: *Sema,
    owner: Air.Inst.Index,
    slot: CfgSurvey.Slot,
    new_arm: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const view = airViewOf(sema);
    const cond_extra = view.extraData(Air.CondBr, dataOf(sema, owner).pl_op.payload);
    const then_arm = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_arm = borrowBody(
        sema,
        cond_extra.end + cond_extra.data.then_body_len,
        cond_extra.data.else_body_len,
    );
    const is_then = slot == .then_body;
    var other_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer other_arm.deinit(gpa);
    // Detach from the backing store before the addExtra below grows it (see BodyRef).
    try other_arm.appendSlice(gpa, (if (is_then) else_arm else then_arm).get());
    const new_extra = try sema.addExtra(Air.CondBr{
        .then_body_len = @intCast(if (is_then) new_arm.len else other_arm.items.len),
        .else_body_len = @intCast(if (is_then) other_arm.items.len else new_arm.len),
        .branch_hints = cond_extra.data.branch_hints,
    });
    try sema.air_extra.ensureUnusedCapacity(gpa, new_arm.len + other_arm.items.len);
    if (is_then) {
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_arm));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(other_arm.items));
    } else {
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(other_arm.items));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_arm));
    }
    setPayload(sema, owner, new_extra);
}
/// Rebuild a switch payload for all arms (comp switch container: every case body + else
/// all replaced; operand/hints/items/ranges carried over as-is. new_arms[c.idx] = the
/// case's new body, new_arms[case_count] = the else's new body. Snapshot first (flat owned
/// flattening), then ensure+append to write back, guarding against reallocation dangling.
fn switchRewriteAll(
    sema: *Sema,
    owner: Air.Inst.Index,
    new_arms: []const std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!bool {
    const gpa = sema.gpa;
    const view = airViewOf(sema);
    const unwrapped_switch = view.unwrapSwitch(owner);
    const switch_operand = unwrapped_switch.operand;
    const case_count = unwrapped_switch.cases_len;
    var flat: std.ArrayListUnmanaged(u32) = .empty;
    defer flat.deinit(gpa);
    // Same formula as unwrapSwitch (the divisor 10 is nonzero, so divCeil cannot fail).
    const branch_hint_bags = std.math.divCeil(usize, @as(usize, case_count) + 1, 10) catch gateFail("divCeil by 10 cannot fail");
    try flat.appendSlice(gpa, view.extra.items[unwrapped_switch.branch_hints_start..][0..branch_hint_bags]);
    var case_iter = unwrapped_switch.iterateCases();
    while (case_iter.next()) |switch_case| {
        const body: []const Air.Inst.Index = new_arms[switch_case.idx].items;
        try flat.appendSlice(gpa, &.{
            @as(u32, @intCast(switch_case.items.len)),
            @as(u32, @intCast(switch_case.ranges.len)),
            @as(u32, @intCast(body.len)),
        });
        try flat.appendSlice(gpa, @ptrCast(switch_case.items));
        try flat.appendSlice(gpa, @ptrCast(switch_case.ranges));
        try flat.appendSlice(gpa, @ptrCast(body));
    }
    const else_body: []const Air.Inst.Index = new_arms[case_count].items; // Last slot = the else's new body
    try flat.appendSlice(gpa, @ptrCast(else_body));
    const new_switch_extra = try sema.addExtra(Air.SwitchBr{
        .cases_len = case_count,
        .else_body_len = @as(u32, @intCast(else_body.len)),
    });
    try sema.air_extra.ensureUnusedCapacity(gpa, flat.items.len);
    sema.air_extra.appendSliceAssumeCapacity(flat.items);
    dataPtrOf(sema, owner).pl_op = .{
        .operand = switch_operand, .payload = new_switch_extra,
    };
    return true;
}
// ==== Part 7: plant resume-head/merge-load emitters ====
/// Emit the plant resume head (after R is labeled: rcasted/rpc re-derived + per-edge loads for
/// this R; walker keys swapped to the fresh loads). Shared by straight-line .z_yield
/// arms and nested splices (out = z_main / fresh arm). Merge-set users skipped (resume head
/// does not dominate off-container use points; they take the currently-loaded value
/// before the use point). false = clean reject (the defence position materializes nothing).
fn plantEmitResumeHead(
    pt: Zcu.PerThread,
    writer: *LowerWriter,
    frame_ptr_ref: Air.Inst.Ref,
    frame_ref: Air.Inst.Ref,
    u32_ptr_ref: Air.Inst.Ref,
    pc_field: u32,
    spill_ty_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, Type),
    spill_slot_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    spill_edges: []const SpillEdge,
    z_load_material_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, ZPlantMat),
    merge_userset: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    resume_id: u32,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    yield_matcher: ?ZYieldMat,
    yield_defs: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    z_resume_load: *std.AutoHashMapUnmanaged(ZUseKey, Air.Inst.Index),
) Zcu.SemaError!bool {
    const gpa = pt.zcu.gpa;
    const zcu = pt.zcu;
    const z_resume_cast = try writer.appendBitcast(frame_ptr_ref, frame_ref);
    const z_resume_pc_ptr = try writer.appendFieldPtr(u32_ptr_ref, z_resume_cast.toRef(), pc_field);
    try out.appendSlice(gpa, &.{ z_resume_cast, z_resume_pc_ptr });
    // Materialize the yield value (resume_mat: this R's z_yield non-void result = the arg
    // drive just stored into the Task.state.resuming payload; drive sets the tag + stores
    // the arg first (need_payload with the same non-zero-width predicate, see
    // driveActorInner). Inside resume head, currently-load -> frame slot (slots reserved by
    // the spill family; other R's yield edges read only the frame, never the Task - the
    // payload differs on every resume). Placement correctness: resume head runs only on the
    // resume path (first entry: dispatch pc=0 falls into the body, suspend exits
    // immediately; resume enters this R straight from dispatch), so state is always
    // .resuming and reading the payload is legal.
    if (yield_matcher) |matcher| {
        const yield_ty = spill_ty_of.get(matcher.def).?;
        const slot_index = spill_slot_of.get(matcher.def).?;
        // The true Task type comes from registration (the hidden param erases to
        // *anyopaque with no layout; cancelPtr-isomorphic typed bitcast).
        const state_ty = matcher.task_ty.fieldType(@as(usize, z_task_field_state), zcu);
        const task_ptr = try writer.appendBitcast(
            Air.internedToRef((try pt.singleMutPtrType(matcher.task_ty)).toIntern()),
            matcher.task,
        );
        const state_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(state_ty)).toIntern()),
            task_ptr.toRef(),
            z_task_field_state,
        );
        const payload_ptr_ty = try pt.singleMutPtrType(yield_ty);
        const payload_ptr = try writer.appendInstIndex(.{
            .tag = .struct_field_ptr_index_2, .data = .{ .ty_op = .{
            .ty = Air.internedToRef(payload_ptr_ty.toIntern()), .operand = state_ptr.toRef(),
        } } });
        const payload_load = try writer.appendLoad(Air.internedToRef(yield_ty.toIntern()), payload_ptr.toRef());
        const slot_ptr = try writer.appendFieldPtr(Air.internedToRef(payload_ptr_ty.toIntern()), z_resume_cast.toRef(), slot_index);
        const slot_store = try writer.appendStore(slot_ptr.toRef(), payload_load.toRef());
        try out.appendSlice(gpa, &.{ task_ptr, state_ptr, payload_ptr, payload_load, slot_ptr, slot_store });
    }
    for (spill_edges) |spill_edge| {
        if (spill_edge.user_segment != resume_id) continue;
        if (merge_userset.contains(spill_edge.user)) continue;
        // Yield edges have no store pre-materialization (no value exists at def time);
        // z_load_material_of is backfilled by this R's current load, so admit.
        if (!z_load_material_of.contains(spill_edge.def) and !yield_defs.contains(spill_edge.def))
            return todo(null, "plant-load-missing");
        const spill_ty = spill_ty_of.get(spill_edge.def).?;
        const field = spill_slot_of.get(spill_edge.def).?;
        const spill_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern());
        const resume_ptr = try writer.appendFieldPtr(spill_ptr_ref, z_resume_cast.toRef(), field);
        const spill_ref = Air.internedToRef(spill_ty.toIntern());
        const resume_load = try writer.appendLoad(spill_ref, resume_ptr.toRef());
        try out.appendSlice(gpa, &.{ resume_ptr, resume_load });
        try z_load_material_of.put(gpa, spill_edge.def, .{ .slot_ptr = resume_ptr, .value = resume_load });
        try z_resume_load.put(gpa, .{ .user = spill_edge.user, .def = spill_edge.def }, resume_load);
    }
    return true;
}
/// Place the plant merge (currently-load before off-container use points: slot pointers
/// derive from the prologue casted - the entry block dominates the whole main body;
/// frame stability is correctness). Synthesize instructions only (the caller lays the
/// body); return the material pair.
fn plantEmitMergeLoad(
    pt: Zcu.PerThread,
    writer: *LowerWriter,
    casted: Air.Inst.Index,
    spill_ty_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, Type),
    spill_slot_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    def: Air.Inst.Index,
) Zcu.SemaError!ZPlantMat {
    const spill_ty = spill_ty_of.get(def).?;
    const field = spill_slot_of.get(def).?;
    const spill_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern());
    const material_slot_ptr = try writer.appendFieldPtr(spill_ptr_ref, casted.toRef(), field);
    const spill_ref = Air.internedToRef(spill_ty.toIntern());
    const material_slot_load = try writer.appendLoad(spill_ref, material_slot_ptr.toRef());
    return .{ .slot_ptr = material_slot_ptr, .value = material_slot_load };
}
/// Emit the ancestor-region materialization (see ResumeRegion + RegionPatch): stores right
/// after their own def, hoisted loads right after the container they belong to. Both rows are
/// found by instruction identity because the splices rebuild these very bodies around the same
/// members, so survey positions no longer index them.
///
/// The store sits immediately after the def rather than before the container: a prefix def
/// lives outside every rebuilt arm, so its store has to run on the entry road, and the entry
/// road is the only road that carries its value. Before the container it would also run on a
/// *later* suspend's resume road - one that re-enters past the def - and the raw value is
/// exactly what is missing there. Right after the def it dominates every suspend nested past
/// it (the slot is current when each resume head reads it) without ever landing on a road that
/// skipped the def. Rewriting the def's own body is enough: one store per def, so sibling
/// containers sharing a prefix share it too.
///
/// The load sits at the container's continuation - the merge block - so whichever arm ran, it
/// dominates every post member and everything nested past it, letting one load serve all of a
/// def's outside uses. A use can sit on several suspends' resume roads (sibling containers);
/// the walker key is taken by the deepest container's load because the rows are registered in
/// member order, and that load dominates each of those roads.
fn plantEmitRegionPatches(
    pt: Zcu.PerThread,
    writer: *LowerWriter,
    sema: *Sema,
    survey: *const CfgSurvey,
    patches: []const RegionPatch,
    casted_idx: Air.Inst.Index,
    spill_ty_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, Type),
    spill_slot_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    merge_load: *std.AutoHashMapUnmanaged(ZUseKey, Air.Inst.Index),
) Zcu.SemaError!bool {
    const gpa = pt.zcu.gpa;
    // Bodies to rewrite: every patch body, plus the body of every stored def (an ancestor
    // prefix def can be stored for a crossing classified against a deeper region body).
    var store_defs: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer store_defs.deinit(gpa);
    var bodies: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer bodies.deinit(gpa);
    for (patches) |patch| {
        try bodies.put(gpa, patch.body, {});
        for (patch.stores.items) |def| try store_defs.put(gpa, def, {});
    }
    var store_it = store_defs.keyIterator();
    while (store_it.next()) |def_ptr| {
        const def_body = survey.body_of.get(def_ptr.*) orelse return todo(null, "plant-region-defbody-nyi");
        try bodies.put(gpa, def_body, {});
    }
    var body_it = bodies.keyIterator();
    while (body_it.next()) |body_ptr| {
        const body = body_ptr.*;
        const members = surveyBodyMembers(sema, survey, body) orelse return todo(null, "plant-region-body-nyi");
        // Copy the list before emitting: the emission below rewrites this very body, so a
        // live re-read would observe partial writes (the handle itself stays valid across
        // the appends; the copy detaches the iteration from our own mutations).
        var member_list: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer member_list.deinit(gpa);
        try member_list.appendSlice(gpa, members.get());
        var new_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer new_body.deinit(gpa);
        for (member_list.items) |member| {
            try new_body.append(gpa, member);
            if (store_defs.contains(member)) {
                const def_ty = spill_ty_of.get(member) orelse return todo(null, "plant-region-slotty-nyi");
                const field = spill_slot_of.get(member) orelse return todo(null, "plant-region-slotslot-nyi");
                const slot_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(def_ty)).toIntern()),
                    casted_idx.toRef(),
                    field,
                );
                const slot_store = try writer.appendStore(slot_ptr.toRef(), member.toRef());
                try new_body.appendSlice(gpa, &.{ slot_ptr, slot_store });
            }
            for (patches) |*patch| {
                if (patch.body != body or patch.container != member) continue;
                // One hoisted load per def (its rows share it; each user keeps its own key).
                var load_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty;
                defer load_of.deinit(gpa);
                for (patch.load_users.items) |row| {
                    const row_entry = try load_of.getOrPut(gpa, row.def);
                    if (!row_entry.found_existing) {
                        const material = try plantEmitMergeLoad(
                            pt, writer, casted_idx, spill_ty_of, spill_slot_of, row.def,
                        );
                        try new_body.appendSlice(gpa, &.{ material.slot_ptr, material.value });
                        row_entry.value_ptr.* = material.value;
                    }
                    try merge_load.put(gpa, .{ .user = row.user, .def = row.def }, row_entry.value_ptr.*);
                }
            }
        }
        const info = survey.bodies.items[body];
        const owner = info.owner orelse return todo(null, "plant-region-owner-nyi");
        switch (info.slot) {
            .block_body, .loop_body => {
                const new_extra = try sema.addExtra(Air.Block{ .body_len = @intCast(new_body.items.len) });
                try sema.air_extra.ensureUnusedCapacity(gpa, new_body.items.len);
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_body.items));
                setPayload(sema, owner, new_extra);
            },
            .then_body, .else_body => try condRewrite(sema, owner, info.slot, new_body.items),
            .case_body, .switch_else => try switchRewrite(sema, owner, info.slot, info.aux_data, new_body.items),
            else => return todo(null, "plant-region-slot-nyi"),
        }
    }
    return true;
}
// ==== Part 8: lowerLeaf (leaf lowering) ====
fn lowerLeaf(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(func_index);

    // The user's return R: non-void (needs result-store).
    const user_ret = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_user_ret_types.get(func_index)) |ret_idx| break :blk ret_idx;
        if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |ret_idx|
            break :blk ret_idx;
        // Third level: a generic instance falls back to the generic_owner (template)'s
        // owner_nav (same chain as the PerThread body hook). Poison-R templates leave
        // this level empty (they skip declaration registration), so per-instance keys
        // registered at instantiation can never cross-talk; concrete-R templates fill
        // it, and a hit there means the instance R agrees.
        if (func.generic_owner != .none) {
            const generic_owner_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(generic_owner_nav)))) |ret_idx| break :blk ret_idx;
        }
        break :blk null;
    };
    const result_ty = user_ret orelse return false;
    // The true Task type (the hidden task param erases to *anyopaque, layout unusable;
    // yield-value materialization must fetch the resuming payload via Task.state, so
    // consult the registry on the same chain as user_ret. miss -> null (ymat assembly
    // falls back to null -> plant-load-missing explicitly rejects, theoretically
    // unreachable: user_ret ahead already guarantees registration).
    const task_ty_opt: ?Type = zFnTaskType(zcu, func_index);
    // Non-void R: open the void-only gate. When the leaf terminates, store the user's
    // return value into the caller-provided result pointer (result_arg, ?*anyopaque),
    // then ret.done; if R is non-void but has no result argument (shape anomaly), the
    // chunk builder rejects.

    // user params = leading .arg of the main body (the trailing 3 are always
    // task/frame/result). (Collection moved down past orig_body decoding; placeholder here.)
    var user_args: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer user_args.deinit(gpa);
    var task_arg: Air.Inst.Index = undefined;
    var frame_arg: Air.Inst.Index = undefined;
    var result_arg: Air.Inst.Index = undefined; // store target at termination for non-void R (?*anyopaque)
    // Spill plan (produced by the cross-block check; consumed by frame layout + build time).
    var spill_edges: std.ArrayListUnmanaged(SpillEdge) = .empty;
    defer spill_edges.deinit(gpa);
    var void_users: std.ArrayListUnmanaged(SpillEdge) = .empty;
    defer void_users.deinit(gpa);
    var spill_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer spill_defs.deinit(gpa);
    var spill_ty_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Type) = .empty;
    defer spill_ty_of.deinit(gpa);
    var spill_slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer spill_slot_of.deinit(gpa);
    // Registry (z_yield non-void results used across suspend: slots go through the spill
    // family (frame slots reserved); materialization loads Task.state.resuming -> frame
    // inside resume head (see plantEmitResumeHead + ZYieldMat; the old resume_mat single-point
    // pre-materialization is gone: the Task payload differs on every resume, so each R
    // must currently-load).
    var yield_defs: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer yield_defs.deinit(gpa);

    // Decode the main body (note: later appends reallocate the items slice, so copy
    // inst indices owned first).
    var orig_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer orig_body.deinit(gpa);
    try orig_body.appendSlice(gpa, bodyRefOf(sema, airViewOf(sema).getMainBody()).get());
    // Instruction tags are read live per use (tagOf re-derives the slice; appends
    // reallocate and dangle any bound slice - R5). This section performs zero appends,
    // but live reads keep the shape uniform with the sections below.
    // CFG survey (observes only, never decides; runs before gates and synthesis;
    // covers REJECT bodies too).
    var survey = CfgSurvey{};
    defer survey.deinit(gpa);
    try survey.run(sema, func_index, bodyRefOf(sema, airViewOf(sema).getMainBody()).get());
    // Collect user params: leading .arg (the trailing 3 are always task/frame/result);
    // zero-width/comptime params have no .arg, so the leading count may fall short of
    // the declared count - no def means no uses, directly compatible.
    {
        var arg_count: u32 = 0;
        for (orig_body.items) |inst| {
            if (tagOf(sema, inst) == .arg) arg_count += 1;
        }
        if (arg_count < z_hidden_param_count) return false;
        const user_count: u32 = arg_count - z_hidden_param_count;
        var seen: u32 = 0;
        for (orig_body.items) |inst| {
            if (tagOf(sema, inst) != .arg) continue;
            seen += 1;
            if (seen <= user_count) try user_args.append(gpa, inst)
                else if (seen == user_count + 1) task_arg = inst
                else if (seen == user_count + 2) frame_arg = inst
                else if (seen == user_count + 3) result_arg = inst;
        }
    }
    const frame_ref = frame_arg.toRef();

    // Rewrite z_task in place as bitcast(task_arg). The Sema-side z_task type is already
    // the true *@Task() (zirZTask instantiated via getZTaskInfo); the rewrite is the
    // mapping itself: same ty_op shape with only the tag swapped, use points untouched;
    // leftover markers zeroed, LLVM takes the native bitcast (an ordinary value, no
    // special handling).
    // The def list comes from the body tree, not the top-level body (see collectBodyTagged).
    {
        const task_ref = task_arg.toRef();
        var task_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer task_defs.deinit(gpa);
        try collectBodyTagged(sema, .z_task, &task_defs, gpa);
        for (task_defs.items) |inst| {
            const ty = dataOf(sema, inst).ty_op.ty;
            setTag(sema, inst, .bitcast);
            dataPtrOf(sema, inst).* = .{ .ty_op = .{ .ty = ty, .operand = task_ref } };
        }
    }

    // Shape gate (structure gate. Admits nesting without loops - if/switch/block/try/
    // dbg_inline containing suspends go to the splitter (including suspends in loop
    // bodies; the plant-loop family is green); survey incomplete -> TODO to stay loud.
    // Termination is ret, a control tail, or a noreturn tail (plant: top-level ret
    // converges to DONE at assembly, in-arm ret converges to DONE via ret-splice; falling
    // off the end is done, see the tail argument; a noreturn tail never reaches DONE).
    // Fetch tags live (zero appends before splitting, borrowing still stable; fetch live
    // uniformly to guard against later append-dangling).
    if (orig_body.items.len == 0) return false;
    const last_tag = tagOf(sema, orig_body.items[orig_body.items.len - 1]);
    // A trailing noreturn loop terminates the body itself (while(true) with no break; its
    // yields are nested loop-body points the survey tree carries); every other shape must
    // end in a ret / control tail that reaches the DONE tail. `.unreach`/`.trap` is the
    // noreturn tail (`@panic` / `unreachable` / `@trap`): it terminates the body as well,
    // only without reaching DONE -- the tail is emitted verbatim and the unified exit tail
    // then sits behind an unreachable instruction, so a resume landing on it panics exactly
    // like a plain fn with the same tail (parity is the point: the earlier note claiming a
    // divergent tail is "unreachable in straight-line-body AIR anyway" was false).
    if (last_tag != .ret_safe and last_tag != .ret and last_tag != .cond_br and
        last_tag != .switch_br and last_tag != .loop and last_tag != .unreach and
        last_tag != .trap) return false;
    if (!survey.complete) return false;
    for (orig_body.items[0 .. orig_body.items.len - 1]) |inst| {
        switch (tagOf(sema, inst)) {
            // Back edges: only the trailing noreturn loop is admitted; a loop in the body
            // middle has no meaning for the label model.
            .loop,
            // Divergent: the tail position is admitted above; a divergent instruction in
            // the middle would silently skip every member behind it (no label model for
            // "the rest of this segment never runs").
            .unreach, .trap,
            => return false,
            else => {},
        }
    }
    // plant-label: suspend-point table (survey.yields fully covers top-level/nested;
    // pos_of/yields straight-line numbers serve only the old edge classifier; plant
    // emission locates via the survey body tree, not this table).
    // Fetch tags live (zero appends before the narrow gate; the gate section already
    // fetches live; uniform caliber).
    var pos_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer pos_of.deinit(gpa);
    var yields: std.ArrayListUnmanaged(u32) = .empty;
    defer yields.deinit(gpa);
    for (orig_body.items, 0..) |inst, i| {
        try pos_of.put(gpa, inst, @intCast(i));
        if (tagOf(sema, inst) == .z_yield) try yields.append(gpa, @intCast(i));
    }
    // Value narrow gate (front gate of the final shape): criterion in leafNarrowGate
    // (isomorphic with the spill edge classifier, empty difference); cross-suspend
    // judgment upgraded to dominance/CFG (value rules unchanged).
    if (try leafNarrowGate(pt, sema, &survey, orig_body.items, &pos_of, yields.items)) return false;

    // plant var framing (zero-mutation gate): every alloc (var slots, top-level + nested)
    // -> frame slots (resume re-entry is a fresh call on a fresh stack, so a true stack
    // alloc loses its old value; frame memory is persistent and survives suspends).
    // Body-independent: slot pointers derived at entry dominate the whole function
    // (reading an uninitialized slot on a conditionally unexecuted path = the user's own
    // undefined semantics); void slots explicitly rejected. The walker's alloc Refs all
    // swap to entry-derived slot pointers; original in-arm .alloc instructions are skipped
    // when splicing/ret-copying (the top level skips at assembly; leftovers are dead
    // allocas, skipping keeps clean; position accounting unaffected - zypos follows
    // original arm order).
    var alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer alloc_defs.deinit(gpa);
    try collectBodyAllocs(sema, &alloc_defs, gpa);
    for (alloc_defs.items) |alloc_inst| {
        const alloc_ty = dataOf(sema, alloc_inst).ty.childType(zcu);
        if (alloc_ty.toIntern() == .void_type) return todo(null, "plant-alloc-void-nyi");
    }

    // Type preparation.
    const actor_ty = actorRetTyOf(zcu) orelse return false;
    const base_refs = try BaseRefs.derive(pt, actor_ty);
    const u32_ref = base_refs.u32_ref;
    const usize_ref = base_refs.usize_ref;
    const u32_ptr_ref = base_refs.u32_ptr_ref;
    const yielded_ref = base_refs.yielded_ref;
    const done_ref = base_refs.done_ref;
    const anyopaque_ptr_ref = base_refs.anyopaque_ptr_ref;


    // (Frame type construction moved past spill planning, see before the prologue:
    // spill slots must be fixed first.)

    // The chunk_of map is gone (segment numbers go through segOf; cross-segment edges
    // are the spill/skip basis; the old else->TOP miss is on record: a seg0 add used by
    // seg1 fails loudly instead of silently miscompiling).
    {
        // Edge classification: TOP defs (args/loads/passthrough) dominate the whole
        // block -> skip; same chunk -> skip; cross-block edges: void -> void_value rewrite
        // (no slot); scalars (int/float/bool/enum/error_set: no pointer possible, store
        // captures the value, source irrelevant) -> spill; everything else (z_yield resume
        // values await the driver layer, alloc stack slots never cross suspends,
        // pointers/aggregates/zero-width) -> skip the function (strict). No need to check
        // the operand side: same-chunk/TOP operands always execute first; the only
        // illegal pattern is a use point crossing a suspend (i.e. this edge).
        const view = airViewOf(sema);
        var walker = RefWalker{ .sema = sema };
        // Fetch tags live per use (material synthesis keeps appending; same live-fetch
        // caliber as segOf).
        for (orig_body.items) |def| {
            const def_segment = segOf(
                sema.air_instructions.items(.tag),
                &pos_of,
                yields.items,
                def,
            ) orelse return false;
            if (def_segment == seg_top) continue;
            const def_tag = tagOf(sema, def);
            // plant var framing: alloc will become a frame slot pointer, not an SSA def;
            // edge classification does not apply.
            if (def_tag == .alloc) continue;
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |user_idx| {
                const user: Air.Inst.Index = @enumFromInt(user_idx);
                if (user == def) continue;
                // Abandoned slots are not body members (see CfgSurvey.isLive).
                if (!survey.isLive(user)) continue;
                const result = try walker.visit(user, .{ .find = def });
                if (!result.ok) return false; // Unknown shape; skip conservatively.
                if (!result.found) continue;
                // Nested users segment by container projection (same chunk is always the
                // same segment; missing -> TODO as before).
                const user_segment = segOf(
                    sema.air_instructions.items(.tag),
                    &pos_of,
                    yields.items,
                    user,
                ) orelse blk: {
                    const outer_pos = outerTopPos(&survey, &pos_of, user) orelse return false;
                    break :blk segAt(yields.items, outer_pos);
                };
                if (user_segment == def_segment) continue;
                if (user_segment == seg_top) return false; // A TOP use takes a chunk value (passthrough
                // has no operands, unreachable anyway; defensive).
                // z_yield values across blocks (the caller already stored the arg into the
                // state.resuming payload).
                // void->void rewrite; zero-width left for later implementation; the rest
                // register slots + edges (materialization in resume_mat, bypassing the
                // scalar gate - ResumeArg may be any type with bit width).
                if (def_tag == .z_yield) {
                    const yield_ty = view.typeOfIndex(def, ip);
                    if (yield_ty.toIntern() == .void_type) {
                        try void_users.append(gpa, .{ .def = def, .user = user, .user_segment = user_segment });
                        continue;
                    }
                    if (yield_ty.toIntern() == .noreturn_type) return false;
                    // Zero-width ResumeArg (struct{}/u0 etc.): zero-bit values, zero-size slots,
                    // loads/stores pass through;
                    // Upstream AIR/LLVM has no special case for zero-size slots (empty fields
                    // in the frame tuple are legal); same road as with-width.
                    try spill_edges.append(gpa, .{ .def = def, .user = user, .user_segment = user_segment });
                    const yield_spill_entry = try spill_ty_of.getOrPut(gpa, def);
                    if (!yield_spill_entry.found_existing) {
                        yield_spill_entry.value_ptr.* = yield_ty;
                        try spill_defs.append(gpa, def);
                        try yield_defs.put(gpa, def, {});
                    }
                    continue;
                }
                const def_ty = view.typeOfIndex(def, ip);
                if (def_ty.toIntern() == .void_type) {
                    try void_users.append(gpa, .{ .def = def, .user = user, .user_segment = user_segment });
                    continue;
                }
                if (def_ty.toIntern() == .noreturn_type) return false;
                // Register pointers across suspend for spill (same invariant as the narrow
                // gate: pointers are permanently frame-stable at gate time; slots store
                // pointer values, resume head loads them back; load/store materialization is
                // generic, type-independent).
                switch (def_ty.zigTypeTag(zcu)) {
                    .int, .float, .comptime_int, .comptime_float, .bool, .@"enum", .error_set, .pointer => {},
                    .optional, .@"union", .@"struct", .array, .vector => {},
                    else => return false,
                }
                try spill_edges.append(gpa, .{ .def = def, .user = user, .user_segment = user_segment });
                const spill_entry = try spill_ty_of.getOrPut(gpa, def);
                if (!spill_entry.found_existing) {
                    spill_entry.value_ptr.* = def_ty;
                    try spill_defs.append(gpa, def);
                }
            }
        }
    }

    // plant scope gate (reject before zero mutation: must precede any append/rewrite,
    // otherwise orphaned material lingers past rollback and the rollback rejects).
    // multi gate: empty suspends rejected; mixed shapes (top-level + nested coexisting)
    // go to the next step; fully-straight / fully-nested supported here. Per-point id =
    // survey order + 1 (resume ids 1..N), same source as spill segment numbers (straight-line
    // number = count of strictly-earlier suspend points).
    if (survey.yields.items.len == 0) return todo(null, "plant-empty-nyi");
    {
        var has_top = false;
        var has_nested = false;
        for (survey.yields.items) |yield_point| {
            if (yield_point.body == 0) has_top = true else has_nested = true;
        }
        if (has_top and has_nested) return todo(null, "plant-mixed-nyi");
    }
    // Nested structure gate (reject before zero mutation; splicing happens once materials
    // are ready): each point admits only then/else/block/case/else/loop arms (ancestors
    // may contain loops - in-arm suspends are taken over by the existing splice;
    // recomputing cond after the R segment keeps back-jump semantics correct;
    // loop-direct bodies are taken over by the block-isomorphic path - payloads are all
    // ty_pl+Block, repeat stays in place, re-entry enters only R segments; scalar spill
    // is empty (survey segment numbers come in the next step; spill's top-level numbers
    // misjudge under nested shapes, so pin with an empty assert first - a misjudgment
    // explicitly rejects instead of miscompiling).
    for (survey.yields.items) |yield_point| {
        if (yield_point.body == 0) continue;
        const body_info = survey.bodies.items[yield_point.body];
        switch (body_info.slot) {
            .then_body, .else_body, .block_body, .case_body, .switch_else, .loop_body => {},
            else => return todo(null, "plant-slot-nyi"),
        }
        if (spill_edges.items.len != 0) return todo(null, "plant-nested-spill-nyi");
    }
    // plant id table (0 = first entry; resume ids 1..N in per-point survey order; EXIT/DONE
    // uniformly trailing as the twin tails). Defined here for shared use by nested-edge
    // synthesis and emission (the straight-line dispatch_ids list is still assembled in the
    // material section). Placement-domain note: user_segment is always the true segment number
    // (same number for the R region / after merge); placement differences (pre-insert at
    // resume head vs load-before-use-point) are distinguished by z_merge_userset, with no
    // extra pseudo numbers.
    const yield_point_count: u32 = @intCast(survey.yields.items.len);
    const z_exit_id: u32 = yield_point_count + 1;
    const z_done_id: u32 = yield_point_count + 2;
    // Suspend-point -> R-number map (survey order + 1; straight-line arms / splices take
    // numbers by inst).
    var resume_id_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer resume_id_of.deinit(gpa);
    for (survey.yields.items, 0..) |yield_point, point_idx| try resume_id_of.put(gpa, yield_point.inst, @intCast(point_idx + 1));
    // Yield-value materialization gate (clarified: surface scope forbids dangling direct
    // references outside arms; merge-garbage is phantom; straight-prefix with value +
    // R-region use points inside nested arms are all admitted (resume head currently-loads
    // per point); direct off-container use points of nested z_yields (theoretically
    // unreachable) are caught at synthesis time per edge with
    // plant-nested-yieldval-merge-nyi explicitly rejecting. Merge user set (segment 1
    // but off-container: resume head does not dominate, currently-load before the use point;
    // walker keys in the emission section). Nested ret users join the set too (ret-splice
    // currently-loads the triple; resume head skips their edges).
    var z_merge_userset: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer z_merge_userset.deinit(gpa);
    // Per-region materialization table (see RegionPatch): ancestor-body crossings emit
    // their stores and hoisted loads in one body rewrite each, after all splices are done.
    var region_patches: std.ArrayListUnmanaged(RegionPatch) = .empty;
    defer {
        for (region_patches.items) |*patch| patch.deinit(gpa);
        region_patches.deinit(gpa);
    }
    // Nested ret pre-gate (zero mutation; splicing runs after yield splicing): top-level
    // ret converges at assembly; non-main then/else/block/try/case/else/loop arms are
    // taken over by ret-splice (depth-independent: first entry executes ret -> store +
    // DONE, resume enters only R and never replays, indirectbr out of loops is
    // LLVM-legal); other slots explicitly rejected.
    {
        const inst_count: u32 = @intCast(sema.air_instructions.len);
        for (0..inst_count) |inst_idx| {
            const inst: Air.Inst.Index = @enumFromInt(inst_idx);
            // Abandoned slots are not body members (see CfgSurvey.isLive): a stale ret
            // slot would otherwise trip the orphan check below.
            if (!survey.isLive(inst)) continue;
            const tag = tagOf(sema, inst);
            if (tag != .ret and tag != .ret_safe) continue;
            if (pos_of.get(inst) != null) continue;
            const body_idx = survey.body_of.get(inst) orelse
                return todo(null, "plant-ret-orphan-nyi");
            const body_info = survey.bodies.items[body_idx];
            switch (body_info.slot) {
                .then_body, .else_body, .block_body, .try_body, .case_body, .switch_else, .loop_body => {},
                else => return todo(null, "plant-ret-slot-nyi"),
            }
            try z_merge_userset.put(gpa, inst, {});
        }
    }
    // Nested-edge synthesis (per suspend point; survey segment numbers: before-container /
    // before-in-arm-suspend = segment 0, after-in-arm-suspend / after-container =
    // segment 1; spill's top-level numbers always misjudge as 0 under nested shapes,
    // re-judged here by body tree. Runs before frame slot allocation, slot numbers
    // contiguous. First-point recognition per (def,user) pair (dedupe: merge use points
    // take the same triple over multiple paths). Placement: post-in-arm-suspend use
    // points go through resume head (dominance holds); post-container use points join the
    // merge set (currently-load before the use point).
    for (survey.yields.items) |yield_point| {
        if (yield_point.body == 0) continue;
        const resume_id = resume_id_of.get(yield_point.inst) orelse return todo(null, "plant-resume-id-missing");
        const body_info = survey.bodies.items[yield_point.body];
        const owner = body_info.owner orelse return todo(null, "plant-orphan-nyi");
        const owner_pos = pos_of.get(owner) orelse outerTopPos(&survey, &pos_of, owner) orelse
            return todo(null, "plant-orphan-nyi");
        const yield_pos: u32 = yield_point.pos;
        // Reads stay live per use (the loop builds side tables only; still, no bound
        // slice survives even a side-table-only loop - R5).
        const cond_arm = body_info.slot == .then_body or body_info.slot == .else_body;
        // Copy the suspend arm (later appends leave old contents alone, but borrowing
        // dangles across appends - copy first to detach).
        var arm_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer arm_insts.deinit(gpa);
        if (cond_arm) {
            const extra_idx = dataOf(sema, owner).pl_op.payload;
            const view = airViewOf(sema);
            const cond_extra = view.extraData(Air.CondBr, extra_idx);
            const arm: BodyRef = if (body_info.slot == .then_body)
                borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len)
            else
                borrowBody(
                    sema,
                    cond_extra.end + cond_extra.data.then_body_len,
                    cond_extra.data.else_body_len,
                );
            // Detach from the backing store (later emission appends; see BodyRef).
            try arm_insts.appendSlice(gpa, arm.get());
        } else if (body_info.slot == .case_body or body_info.slot == .switch_else) {
            // Switch arm (helper snapshot; loop_switch_br goes to the next step,
            // explicitly rejected first).
            if (tagOf(sema, owner) != .switch_br)
                return todo(null, "plant-switch-loop-nyi");
            try switchArm(sema, owner, body_info.slot, body_info.aux_data, &arm_insts);
        } else {
            const extra_idx = dataOf(sema, owner).ty_pl.payload;
            const view = airViewOf(sema);
            const owner_extra = view.extraData(Air.Block, extra_idx);
            const arm = borrowBody(sema, owner_extra.end, owner_extra.data.body_len);
            try arm_insts.appendSlice(gpa, arm.get());
        }
        var arm_idx_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
        defer arm_idx_of.deinit(gpa);
        for (arm_insts.items, 0..) |arg_inst, k| try arm_idx_of.put(gpa, arg_inst, @intCast(k));
        // Ancestor bodies of this suspend (see ResumeRegion): their skipped prefixes
        // contribute slot candidates, their post-container members take the reload instead of
        // a direct read.
        var resume_regions: std.ArrayListUnmanaged(ResumeRegion) = .empty;
        defer {
            for (resume_regions.items) |*region| region.deinit(gpa);
            resume_regions.deinit(gpa);
        }
        if (!try collectResumeRegions(sema, &survey, yield_point.body, &resume_regions, gpa))
            return todo(null, "plant-resume-region-nyi");
        // Candidate defs: non-TOP before the top-level container + non-TOP before the
        // in-arm suspend (the suspend point itself excluded).
        var candidate_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer candidate_defs.deinit(gpa);
        for (orig_body.items) |def_inst| {
            const def_pos = pos_of.get(def_inst) orelse continue;
            if (def_pos >= owner_pos) continue;
            if (isSegTop(tagOf(sema, def_inst))) continue;
            if (tagOf(sema, def_inst) == .alloc) continue; // var framing, not an SSA def
            try candidate_defs.append(gpa, def_inst);
        }
        for (arm_insts.items, 0..) |def_inst, k| {
            if (k >= yield_pos) break;
            if (isSegTop(tagOf(sema, def_inst))) continue;
            if (tagOf(sema, def_inst) == .alloc) continue; // var framing, not an SSA def
            try candidate_defs.append(gpa, def_inst);
        }
        for (resume_regions.items) |*region| try candidate_defs.appendSlice(gpa, region.skip_defs.items);
        var walker = RefWalker{ .sema = sema };
        const air_view = airViewOf(sema);
        const inst_count: u32 = @intCast(sema.air_instructions.len);
        for (candidate_defs.items) |def| {
            for (0..inst_count) |user_idx| {
                const user: Air.Inst.Index = @enumFromInt(user_idx);
                if (user == def) continue;
                // Abandoned slots are not body members (see CfgSurvey.isLive).
                if (!survey.isLive(user)) continue;
                const visit_result = try walker.visit(user, .{ .find = def });
                if (!visit_result.ok) return todo(null, "plant-nested-walk-nyi");
                if (!visit_result.found) continue;
                // Segment use points: after-in-arm-suspend = R region; after-top-level-container
                // = merge; everything else (before-in-arm-suspend / before-top-level-container /
                // the container itself / elsewhere in the same container) is first-item order,
                // no cross-suspend. Nested members project through suspendBodyPos (their
                // outermost ancestor inside the suspend body carries the position); direct
                // membership is the one-level case of the same walk.
                var is_crossing = false;
                var is_merge = false;
                var region_idx: ?usize = null;
                if (suspendBodyPos(&survey, &arm_idx_of, yield_point.body, user)) |arm_pos| {
                    if (arm_pos > yield_pos) is_crossing = true;
                } else if (pos_of.get(user)) |user_pos| {
                    if (user_pos > owner_pos) {
                        is_crossing = true;
                        is_merge = true;
                    }
                } else if (resumeRegionOf(resume_regions.items, &survey, user)) |region_of_user| {
                    // Same iteration, past the container that holds the suspend: reached on
                    // the resume road only, hence a skipped-prefix def does not dominate it.
                    // The reload lands at the container's continuation (a merge point), not
                    // in the arm: an entry-road path that never suspends reads the same
                    // slot there.
                    is_crossing = true;
                    is_merge = true;
                    region_idx = region_of_user;
                } else if (outerTopPos(&survey, &pos_of, user)) |outer_pos| {
                    if (outer_pos != owner_pos) return todo(null, "plant-nested-use-nyi");
                } else return todo(null, "plant-nested-use-nyi");
                if (!is_crossing) continue;
                // Same predicate (void / noreturn / non-scalars strictly rejected; pointers
                // and aggregates go to the next step).
                const def_ty = air_view.typeOfIndex(def, ip);
                if (def_ty.toIntern() == .void_type) return todo(null, "plant-nested-void-nyi");
                if (def_ty.toIntern() == .noreturn_type) return todo(null, "plant-nested-noret-nyi");
                switch (def_ty.zigTypeTag(zcu)) {
                    .int, .float, .comptime_int, .comptime_float, .bool, .@"enum", .error_set => {},
                    else => {
                        return todo(null, "plant-nested-scalar-nyi");
                    },
                }
                // Dedupe: first-point recognition per (def,user) pair (merge use points take
                // the same triple over multiple paths; R-region use points are naturally
                // single-homed, other points necessarily classify as first-item order and skip).
                var is_duplicate = false;
                for (spill_edges.items) |spill_edge| {
                    if (spill_edge.def == def and spill_edge.user == user) {
                        is_duplicate = true;
                        break;
                    }
                }
                if (!is_duplicate) {
                    // Backstop for dangling direct off-arm use points (surface scope forbids direct
                    // references; rare in well-formed AIR): a nested z_yield's value referenced
                    // directly by an off-container use point -> the unsuspended path reads an
                    // unmaterialized slot = silent garbage, explicitly rejected. straight-prefix
                    // yields (positioned in pos_of) are unrestricted: straight lines suspend
                    // unconditionally first, first entry always passes through their resume head
                    // materialization, merge-load always valid.
                    if (is_merge and tagOf(sema, def) == .z_yield and pos_of.get(def) == null)
                        return todo(null, "plant-nested-yieldval-merge-nyi");
                    try spill_edges.append(gpa, .{ .def = def, .user = user, .user_segment = resume_id });
                    if (is_merge) try z_merge_userset.put(gpa, user, {});
                }
                // Region rows are recorded per (region, def, user) even when the edge itself
                // is a duplicate: the same use can sit on the resume road of several suspends
                // (sibling containers), and each region's load row has to exist. The emission
                // walks members in order, so the deepest container's load registers last and
                // wins the walker key - the one that dominates every one of those roads.
                if (region_idx) |region_of_user|
                    try recordRegionCrossing(
                        &region_patches,
                        gpa,
                        &resume_regions.items[region_of_user],
                        def,
                        user,
                    );
                const spill_entry = try spill_ty_of.getOrPut(gpa, def);
                if (!spill_entry.found_existing) {
                    spill_entry.value_ptr.* = def_ty;
                    try spill_defs.append(gpa, def);
                }
            }
        }
        // Every crossing of a skipped-prefix def needs its store (both roads read the slot),
        // even the ones the resume head serves: that road skips the prefix too. Edge scan
        // keeps it exact - no crossing, no store.
        for (resume_regions.items) |*region| {
            for (region.skip_defs.items) |prefix_def| {
                for (spill_edges.items) |spill_edge| {
                    if (spill_edge.def != prefix_def or spill_edge.user_segment != resume_id) continue;
                    try recordRegionStore(&region_patches, gpa, region, prefix_def);
                    break;
                }
            }
        }
        // Value users of the suspend point itself (spill sees only top-level defs; nobody
        // classifies nested yields themselves, filled in here - if-expr br-operands / var
        // stores are all of this kind; without the fill, dangling consumption of markers
        // (self-check assertion fires, rollback)). void -> void_users rewrite; noreturn /
        // zero-width explicitly rejected (same predicate as spill); the rest register slots
        // + edges (bypassing the scalar gate - ResumeArg may be any type with bit width,
        // spill treats it the same); after-in-arm-suspend = R region (resume head
        // currently-loads + ymat materializes); after-top-level-container = merge (nested
        // yields directly referenced outside the container are theoretically unreachable,
        // explicitly rejected); everything else (before-suspend / before-container /
        // elsewhere) is first-item order, skip.
        {
            const yield_ty = air_view.typeOfIndex(yield_point.inst, ip);
            for (0..inst_count) |user_idx| {
                const user: Air.Inst.Index = @enumFromInt(user_idx);
                if (user == yield_point.inst) continue;
                // Abandoned slots are not body members (see CfgSurvey.isLive).
                if (!survey.isLive(user)) continue;
                const visit_result = try walker.visit(user, .{ .find = yield_point.inst });
                if (!visit_result.ok) return todo(null, "plant-nested-walk-nyi");
                if (!visit_result.found) continue;
                var is_crossing = false;
                var is_merge = false;
                if (suspendBodyPos(&survey, &arm_idx_of, yield_point.body, user)) |arm_pos| {
                    if (arm_pos > yield_pos) is_crossing = true;
                } else if (pos_of.get(user)) |user_pos| {
                    if (user_pos > owner_pos) {
                        is_crossing = true;
                        is_merge = true;
                    }
                } else if (resumeRegionOf(resume_regions.items, &survey, user) != null) {
                    // Same iteration, past the container that holds the suspend (see the
                    // candidate-def classifier above): the reload lands at the container's
                    // continuation, so a merge-yield backstop below still applies.
                    is_crossing = true;
                    is_merge = true;
                } else if (outerTopPos(&survey, &pos_of, user)) |outer_pos| {
                    if (outer_pos != owner_pos) return todo(null, "plant-nested-use-nyi");
                } else return todo(null, "plant-nested-use-nyi");
                if (!is_crossing) continue;
                if (yield_ty.toIntern() == .void_type) {
                    try void_users.append(gpa, .{ .def = yield_point.inst, .user = user, .user_segment = resume_id });
                    continue;
                }
                if (yield_ty.toIntern() == .noreturn_type) return todo(null, "plant-nested-noret-nyi");
                // Zero-width same as above (same road as spill; currently-loaded R-region
                // values inside nested arms pass through too).
                if (is_merge) return todo(null, "plant-nested-yieldval-merge-nyi");
                var is_duplicate = false;
                for (spill_edges.items) |spill_edge| {
                    if (spill_edge.def == yield_point.inst and spill_edge.user == user) {
                        is_duplicate = true;
                        break;
                    }
                }
                if (is_duplicate) continue;
                try spill_edges.append(gpa, .{ .def = yield_point.inst, .user = user, .user_segment = resume_id });
                const yield_spill_entry = try spill_ty_of.getOrPut(gpa, yield_point.inst);
                if (!yield_spill_entry.found_existing) {
                    yield_spill_entry.value_ptr.* = yield_ty;
                    try spill_defs.append(gpa, yield_point.inst);
                    try yield_defs.put(gpa, yield_point.inst, {});
                }
            }
        }
    }
    // Resume semantics (clarified, no gate): every re-entry (first call / resume) executes
    // from the function head; the prologue (casted/pc_ptr/base/param-loads/result) always
    // recomputes + dispatches to R again - so prologue values are valid on all paths
    // (params used across suspends, result stores of non-void R all legal; probe
    // comp-nonvoid-child-next-seg: the resume item re-runs the prologue and the result
    // write lands correctly). Only in-segment defs (e.g. a seg0 arithmetic value) used across
    // segments are garbage and must go through the frame (i.e. the spill gate). resume head's
    // rcasted/rpc/rfp re-derivation is redundant (prologue values are already valid;
    // TODO: reuse the prologue values).

    // Frame type: tuple {pc: u32, p0.., s0..} (param types come from .arg
    // self-description; spill slots appended at the tail (field = 1 + user_count + k); the
    // store side closes the loop with the same predicate in the same order.
    var frame = FrameLayout{};
    defer frame.deinit(gpa);
    try frame.appendPc(gpa);
    for (user_args.items) |arg_inst| {
        try frame.appendParam(gpa, dataOf(sema, arg_inst).arg.ty.toType().toIntern());
    }
    // plant var framing: alloc slots (fixed frame zone, before spill slots; slot pointers
    // derived at entry).
    var alloc_slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer alloc_slot_of.deinit(gpa);
    for (alloc_defs.items) |alloc_def| {
        const alloc_ty = dataOf(sema, alloc_def).ty.childType(zcu);
        try alloc_slot_of.put(gpa, alloc_def, try frame.appendVar(gpa, alloc_ty.toIntern()));
    }
    for (spill_defs.items) |def| {
        try spill_slot_of.put(gpa, def, try frame.appendSpillLike(gpa, spill_ty_of.get(def).?.toIntern()));
    }
    const frame_ty = try frame.tupleType(gpa, pt);
    const frame_ptr_ty = try pt.singleMutPtrType(frame_ty);
    const frame_ptr_ref = Air.internedToRef(frame_ptr_ty.toIntern());

    var writer = LowerWriter{ .sema = sema };

    // Synthesize the prologue: address-class instructions (bitcast/field_ptr/base)
    // hoisted to the top level (LLVM dominance load-bearing: entry defs dominate the
    // whole function, cross-block references legal); the per-pass dispatch
    // (load/intcast/add/indirectbr) stays inside the entry block.
    const frame_access = try emitFrameAccess(&writer, frame_ptr_ref, frame_ref, u32_ptr_ref, usize_ref);
    const casted_idx = frame_access.casted_idx;
    const pc_ptr_idx = frame_access.pc_ptr_idx;
    const base_idx = frame_access.base_idx;
    // param loads (once at top level; params are immutable, reloading on resume harmless;
    // synthesized unconditionally after deliveness - dead loads are LLVM-DCE's backstop,
    // saving a whole-AIR find scan per round; the comp side was unconditional all along,
    // likewise).
    var param_loads: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer param_loads.deinit(gpa);
    {
        var walker = RefWalker{ .sema = sema };
        for (user_args.items, 0..) |arg_inst, param_idx| {
            const field: u32 = @intCast(param_idx + 1);
            const param = try emitParamLoad(pt, &writer, casted_idx, arg_inst, field);
            const param_load = param.load;
            try param_loads.append(gpa, param.field_ptr);
            try param_loads.append(gpa, param_load);
            // Rewrite uses arg->load (full flat scan; no appends inside the walker, slices
            // stable).
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |user_idx| {
                const user: Air.Inst.Index = @enumFromInt(user_idx);
                if (user == arg_inst) continue;
                // Abandoned slots are not body members (see CfgSurvey.isLive).
                if (!survey.isLive(user)) continue;
                const result = try walker.visit(user,
                    .{ .replace = .{ .old = arg_inst, .new = param_load.toRef() } });
                if (!result.ok) return false;
            }
        }
    }
    // Non-void R: pre-synthesize the result pointer (main body top level; ABI
    // load-bearing: resume re-calls leave parameter slots undef, cross-suspend values
    // must travel the frame, result_ptr derived once at entry stays valid).
    // Unwrap result_arg(?*anyopaque) -> *anyopaque -> bitcast *R.
    var result_ptr_ref: ?Air.Inst.Ref = null;
    var result_ptr_insts: [2]Air.Inst.Index = undefined;
    if (result_ty != .void_type) {
        const result = try emitResultPointer(
            pt,
            &writer,
            anyopaque_ptr_ref,
            result_arg.toRef(),
            Type.fromInterned(result_ty),
        );
        result_ptr_ref = result.ref;
        result_ptr_insts = result.insts;
    }
    // Materialization (resume_mat): resume head currently-loads inside plantEmitResumeHead (see
    // ZYieldMat). Dispatch material (pc load/intcast/add): rebuilt inside the entry
    // block further below (see assembly next).

    // plant-label emission: expand suspend points in place. Layout (main body top-level
    // sequence, original order): [passthrough kept] prologue(casted/pc_ptr/base/
    // param_loads/result) entry: [pc load, intcast, add, z_indirectbr(target,[0,resume ids]),
    // z_label(0)] orig_body as-is (z_yield expanded in place into suspend sequences; ret
    // expanded in place into completion sequences) tail: [z_label(EXIT) unified suspend
    // exit, ret.yielded]. Suspend sequence (at z_yield, replacing 1 instruction with N
    // in place; three-stage shape: suspend-store -> indirect_jump(exit) -> label l_k):
    // [z_labeladdr(R) address-take, sub(R-base), trunc u32, store pc, z_br(exit)] +
    // following [z_label(R) label] (the R body = following original instructions untouched
    // + loads pre-inserted). Design rationale: a suspend action must never end with ret -
    // ret terminates the function, leaving the following R bodies / unified tail nowhere
    // to land; it must return through the EXIT unified tail. Reloading the yield tail is
    // redundant; resume re-enters through the entry dispatch. R labeling (z_label(R)):
    // immediately after the suspend z_br (LLVM continue rule enters R's BB). Completion
    // sequence (at ret, expanded in place): [result store?, ret.done] (single tail ret,
    // true termination). Unified exit tail: [z_label(EXIT), ret.yielded] (suspends jump
    // here to return). spill: store immediately after def; R use points rewritten to
    // resume head loads (walker rewrite, after all appends finish). Main sequence assembly:
    // R id allocation (0 = first entry, suspend points numbered one by one) + prologue +
    // entry + orig as-is + z_yield/ret in-place expansion + walker rewrite. (The plant
    // scope gate moved before the post-spill zero-mutation zone, see above. Per-point
    // suspend numbers in resume_id_of.) R/EXIT/DONE dispatch_ids are defined after the structure gate
    // (shared with nested synthesis); assemble the jump target table here:
    // [0, resume1..N, EXIT, DONE] (per-point numbers share the survey-order+1 source with
    // resume_id_of).
    var dispatch_ids: std.ArrayListUnmanaged(u32) = .empty;
    defer dispatch_ids.deinit(gpa);
    try dispatch_ids.append(gpa, 0);
    for (survey.yields.items, 0..) |_, point_idx| try dispatch_ids.append(gpa, @intCast(point_idx + 1));
    try dispatch_ids.appendSlice(gpa, &.{ z_exit_id, z_done_id });
    // spill materials (plant version: store immediately after def, loads pre-inserted
    // after R labeling; key=(def,resume_id)). z_yield values across suspend: no value exists to
    // store at def time (resume values arrive at resume time), so skip store
    // pre-materialization; Task->frame loading happens inside resume head (see plantEmitResumeHead),
    // z_load_material_of backfilled by resume head's current load (the guard admits yield_defs).
    var z_store_material: std.AutoHashMapUnmanaged(Air.Inst.Index, ZPlantMat) = .empty;
    defer z_store_material.deinit(gpa);
    var z_load_material_of: std.AutoHashMapUnmanaged(Air.Inst.Index, ZPlantMat) = .empty;
    defer z_load_material_of.deinit(gpa);
    // Merge placement keys ((user,def) -> currently-load load before the use point;
    // multiple defs of the same user each get one key, each one triple).
    var z_merge_load: std.AutoHashMapUnmanaged(ZUseKey, Air.Inst.Index) = .empty;
    defer z_merge_load.deinit(gpa);
    // resume head placement keys ((user,def) -> this R's currently-loaded load; multiple
    // cross-segment edges of the same def each stay exact - z_load_material_of overwritten by the
    // last write per def would mischain an early-segment use point to a later-segment
    // load (use-before-def), see the yieldval-multi case).
    var z_resume_load: std.AutoHashMapUnmanaged(ZUseKey, Air.Inst.Index) = .empty;
    defer z_resume_load.deinit(gpa);
    for (spill_defs.items) |def| {
        if (yield_defs.contains(def)) continue; // Yield edges have no value at def time;
        // store pre-materialization skipped (resume head currently-loads).
        const spill_ty = spill_ty_of.get(def).?;
        const field = spill_slot_of.get(def).?;
        const spill_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern());
        const store_slot_ptr = try writer.appendFieldPtr(spill_ptr_ref, casted_idx.toRef(), field);
        const store_slot_store = try writer.appendStore(store_slot_ptr.toRef(), def.toRef());
        try z_store_material.put(gpa, def, .{ .slot_ptr = store_slot_ptr, .value = store_slot_store });
        const spill_ref = Air.internedToRef(spill_ty.toIntern());
        const slot_ptr = try writer.appendFieldPtr(spill_ptr_ref, casted_idx.toRef(), field);
        const slot_load = try writer.appendLoad(spill_ref, slot_ptr.toRef());
        try z_load_material_of.put(gpa, def, .{ .slot_ptr = slot_ptr, .value = slot_load });
    }
    // Entry material: pc load/intcast/add (inside the entry zone, the linear section at
    // the main body head; first entry executes by fall-through, indirectbr jumps away
    // after dispatch - later sections enter only through dispatch).
    const dispatch = try emitEntryDispatch(
        &writer,
        pc_ptr_idx.toRef(),
        base_idx.toRef(),
        u32_ref,
        usize_ref,
        dispatch_ids.items,
    );
    // base address-taking (entry dispatch addend; labeled by the first z_label(0), see
    // assembly).
    const z_base_addr = try writer.appendZLabelAddr(0, usize_ref);
    // Assemble the main sequence: prologue pieces + entry zone + orig in-place expansion.
    // Suspend-sequence materials synthesized live per station (R address-take sub/trunc/
    // store one set per point: R numbers differ; label z_label(R) lands after the suspend
    // sequence - address-take/label separation: forward references legal, BBs built
    // lazily).
    // base bootstrapping: the address-taken z_labeladdr(0) always equals the first label's
    // address - the first label z_label(0) lands in the same BB right after
    // (bootstrapped, no pre-building needed; the same as master label_addr forward
    // references).
    // Splice nested suspend points (per point; multiple points in one arm go in descending
    // pos order - expand the later point first so earlier indices don't move; different
    // arms never interfere; re-read the owner payload every round. Expand in place inside
    // the arm; container structure untouched. dual first shape: then/else arms each
    // [.., z_yield, ..] -> [.., seq, z_label(Rk), ..]. Copy old arms first to detach
    // (extra is read-only borrowed; later appends may reallocate); new payloads point back
    // at the owner (re-fetch data slices after appends, guarding against tags/extra
    // reallocation dangling).
    var nested_points: std.ArrayListUnmanaged(CfgSurvey.YieldSite) = .empty;
    defer nested_points.deinit(gpa);
    for (survey.yields.items) |yield_point| {
        if (yield_point.body == 0) continue;
        try nested_points.append(gpa, yield_point);
    }
    std.mem.sort(CfgSurvey.YieldSite, nested_points.items, {}, struct {
        fn lessThan(_: void, lhs: CfgSurvey.YieldSite, rhs: CfgSurvey.YieldSite) bool {
            return lhs.pos > rhs.pos;
        }
    }.lessThan);
    for (nested_points.items) |nested_point| {
        const resume_id = resume_id_of.get(nested_point.inst) orelse return todo(null, "plant-resume-id-missing");
        const body_info = survey.bodies.items[nested_point.body];
        const owner = body_info.owner orelse return todo(null, "plant-orphan-nyi");
        const owner_tag = tagOf(sema, owner);
        const cond_arm = body_info.slot == .then_body or body_info.slot == .else_body;
        const switch_arm = body_info.slot == .case_body or body_info.slot == .switch_else;
        if (cond_arm and owner_tag != .cond_br) return todo(null, "plant-arm-mismatch");
        if (body_info.slot == .block_body and owner_tag != .block) return todo(null, "plant-arm-mismatch");
        if (body_info.slot == .loop_body and owner_tag != .loop) return todo(null, "plant-arm-mismatch");
        if (switch_arm and owner_tag != .switch_br) return todo(null, "plant-switch-loop-nyi");
        if (!cond_arm and body_info.slot != .block_body and body_info.slot != .loop_body and !switch_arm)
            return todo(null, "plant-arm-mismatch");
        var old_then: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer old_then.deinit(gpa);
        var old_else: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer old_else.deinit(gpa);
        var old_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer old_body.deinit(gpa);
        var old_switch: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer old_switch.deinit(gpa);
        var branch_hints: Air.CondBr.BranchHints = .{};
        if (cond_arm) {
            const extra_idx = dataOf(sema, owner).pl_op.payload;
            const view = airViewOf(sema);
            const cond_extra = view.extraData(Air.CondBr, extra_idx);
            branch_hints = cond_extra.data.branch_hints;
            const then_arm = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            const else_arm = borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
            try old_then.appendSlice(gpa, then_arm.get());
            try old_else.appendSlice(gpa, else_arm.get());
        } else if (switch_arm) {
            try switchArm(sema, owner, body_info.slot, body_info.aux_data, &old_switch);
        } else {
            const extra_idx = dataOf(sema, owner).ty_pl.payload;
            const view = airViewOf(sema);
            const owner_extra = view.extraData(Air.Block, extra_idx);
            const body_src = borrowBody(sema, owner_extra.end, owner_extra.data.body_len);
            try old_body.appendSlice(gpa, body_src.get());
        }
        // Synthesize the suspend sequence now (one set per point: R numbers differ;
        // definition points land inside the arm, before use points).
        const z_resume_addr = try writer.appendZLabelAddr(resume_id, usize_ref);
        const z_pc_offset = try writer.appendSub(z_resume_addr.toRef(), base_idx.toRef());
        const z_pc_offset32 = try writer.appendTrunc(u32_ref, z_pc_offset.toRef());
        const z_pc_store = try writer.appendStore(pc_ptr_idx.toRef(), z_pc_offset32.toRef());
        // R arm exits converge with a static direct jump (exit always labeled;
        // labeladdr+indirectbr retired).
        const z_exit_jump = try writer.appendZBr(z_exit_id);
        const z_resume_label = try writer.appendZLabel(resume_id);
        const yield_pos: usize = nested_point.pos;
        var new_arm_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer new_arm_insts.deinit(gpa);
        // Arm source selection (three slots share the middle section): cond takes one side;
        // block/loop are singletons (loop payloads share the block shape); switch goes
        // through the helper snapshot.
        const source_arm = if (cond_arm)
            (if (body_info.slot == .then_body) &old_then else &old_else)
        else if (body_info.slot == .block_body or body_info.slot == .loop_body)
            &old_body
        else &old_switch;
        if (yield_pos >= source_arm.items.len or source_arm.items[yield_pos] != nested_point.inst)
            return todo(null, "plant-arm-mismatch");
        // Stores of pre-suspend defs inside the arm follow in place (top-level defs are
        // handled by the assembly's else arm); skip .alloc (framing leftover dead
        // instructions, isomorphic with top-level assembly; position accounting follows
        // original arm order, unaffected).
        for (source_arm.items[0..yield_pos]) |arm_member| {
            if (tagOf(sema, arm_member) == .alloc) continue;
            try new_arm_insts.append(gpa, arm_member);
            if (z_store_material.get(arm_member)) |store_entry|
                try new_arm_insts.appendSlice(gpa, &.{ store_entry.slot_ptr, store_entry.value });
        }
        try new_arm_insts.appendSlice(gpa, &.{ z_resume_addr, z_pc_offset, z_pc_offset32, z_pc_store, z_exit_jump, z_resume_label });
        // resume head loads emitted once for shared use (R-region use points; merge-set users
        // skipped, taking currently-load before the use point).
        const yield_matcher: ?ZYieldMat = yieldMatOf(&yield_defs, task_ty_opt, nested_point.inst, task_arg.toRef());
        if (!try plantEmitResumeHead(
            pt, &writer, frame_ptr_ref, frame_ref, u32_ptr_ref, z_frame_field_pc,
            &spill_ty_of, &spill_slot_of, spill_edges.items, &z_load_material_of, &z_merge_userset,
            resume_id, &new_arm_insts, yield_matcher, &yield_defs, &z_resume_load,
        )) return false;
        for (source_arm.items[yield_pos + 1 ..]) |arm_member| {
            if (tagOf(sema, arm_member) == .alloc) continue;
            try new_arm_insts.append(gpa, arm_member);
        }
        // Write back (three slots): cond reassembles both arms; block is a singleton;
        // switch rebuilds wholesale (helper).
        if (cond_arm) {
            const is_then = body_info.slot == .then_body;
            const new_extra = try sema.addExtra(Air.CondBr{
                .then_body_len = @intCast(if (is_then) new_arm_insts.items.len else old_then.items.len),
                .else_body_len = @intCast(if (is_then) old_else.items.len else new_arm_insts.items.len),
                .branch_hints = branch_hints,
            });
            const other_arm = if (is_then) old_else.items else old_then.items;
            try sema.air_extra.ensureUnusedCapacity(gpa, new_arm_insts.items.len + other_arm.len);
            if (is_then) {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_arm_insts.items));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(other_arm));
            } else {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(other_arm));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_arm_insts.items));
            }
            setPayload(sema, owner, new_extra);
        } else if (body_info.slot == .block_body or body_info.slot == .loop_body) {
            const new_extra = try sema.addExtra(Air.Block{ .body_len = @intCast(new_arm_insts.items.len) });
            try sema.air_extra.ensureUnusedCapacity(gpa, new_arm_insts.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_arm_insts.items));
            setPayload(sema, owner, new_extra);
        } else {
            try switchRewrite(sema, owner, body_info.slot, body_info.aux_data, new_arm_insts.items);
        }
    }
    // Converge nested rets (direct rets in all non-main then/else/block/try/case/else/loop
    // arms -> [store?, jump DONE]; ret = valued completion, same for first-item/resume -
    // resume enters only R segments and never replays other arms. Operands across suspends
    // currently-load the triple (merge keys reused, dominance always holds); re-read arm
    // bodies after yield splicing, ord irrelevant).
    for (survey.bodies.items, 0..) |body_info, body_idx| {
        if (body_idx == 0) continue;
        const cond_arm = body_info.slot == .then_body or body_info.slot == .else_body;
        // Other slots already rejected by the pre-gate; nothing to do without ret.
        if (!cond_arm and
            body_info.slot != .block_body and
            body_info.slot != .loop_body and
            body_info.slot != .try_body and
            body_info.slot != .case_body and
            body_info.slot != .switch_else) continue;
        const owner = body_info.owner orelse return todo(null, "plant-ret-orphan-nyi");
        var arm_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer arm_insts.deinit(gpa);
        if (cond_arm) {
            const extra_idx = dataOf(sema, owner).pl_op.payload;
            const view = airViewOf(sema);
            const cond_extra = view.extraData(Air.CondBr, extra_idx);
            const arm: BodyRef = if (body_info.slot == .then_body)
                borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len)
            else
                borrowBody(
                    sema,
                    cond_extra.end + cond_extra.data.then_body_len,
                    cond_extra.data.else_body_len,
                );
            // Detach from the backing store (later emission appends; see BodyRef).
            try arm_insts.appendSlice(gpa, arm.get());
        } else if (body_info.slot == .try_body) {
            // try arm (Sema error path: try_body is always the error-return section; user
            // suspends never land here - the ret operand is the in-arm error value,
            // linearly dominated within the arm, stored as-is; payload must keep the operand).
            const extra_idx = dataOf(sema, owner).pl_op;
            const view = airViewOf(sema);
            const owner_extra = view.extraData(Air.Try, extra_idx.payload);
            const arm = borrowBody(sema, owner_extra.end, owner_extra.data.body_len);
            try arm_insts.appendSlice(gpa, arm.get());
        } else if (body_info.slot == .case_body or body_info.slot == .switch_else) {
            // Switch arm (helper snapshot; loop_switch_br goes to the next step,
            // explicitly rejected first).
            const owner_tag = tagOf(sema, owner);
            if (owner_tag != .switch_br) return todo(null, "plant-switch-loop-nyi");
            try switchArm(sema, owner, body_info.slot, body_info.aux_data, &arm_insts);
        } else {
            const extra_idx = dataOf(sema, owner).ty_pl.payload;
            const view = airViewOf(sema);
            const owner_extra = view.extraData(Air.Block, extra_idx);
            const arm = borrowBody(sema, owner_extra.end, owner_extra.data.body_len);
            try arm_insts.appendSlice(gpa, arm.get());
        }
        var has_ret = false;
        for (arm_insts.items) |arm_member| {
            const member_tag = tagOf(sema, arm_member);
            if (member_tag == .ret or member_tag == .ret_safe) {
                has_ret = true;
                break;
            }
        }
        if (!has_ret) continue;
        var converged_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer converged_arm.deinit(gpa);
        for (arm_insts.items) |arm_member| {
            const member_tag = tagOf(sema, arm_member);
            if (member_tag == .alloc) continue; // Framing leftover dead instruction, skipped
            // (isomorphic with top-level assembly).
            if (member_tag != .ret and member_tag != .ret_safe) {
                try converged_arm.append(gpa, arm_member);
                continue;
            }
            // Resolve operands: cross-suspend edges currently-load the triple (merge keys;
            // walker reused), otherwise as-is (linearly dominated within the arm /
            // first-item order - resume never replays non-R segments).
            var ret_value_ref: Air.Inst.Ref = dataOf(sema, arm_member).un_op;
            for (spill_edges.items) |spill_edge| {
                if (spill_edge.user != arm_member) continue;
                const merge_material = try plantEmitMergeLoad(
                    pt, &writer, casted_idx, &spill_ty_of, &spill_slot_of, spill_edge.def,
                );
                try converged_arm.appendSlice(gpa, &.{ merge_material.slot_ptr, merge_material.value });
                try z_merge_load.put(gpa, .{ .user = spill_edge.user, .def = spill_edge.def }, merge_material.value);
                ret_value_ref = merge_material.value.toRef();
            }
            if (result_ptr_ref) |result_ptr| {
                const result_store = try writer.appendStore(result_ptr, ret_value_ref);
                try converged_arm.append(gpa, result_store);
            }
            // R-done converges with a static direct jump to DONE (labeladdr+indirectbr
            // retired).
            const done_jump = try writer.appendZBr(z_done_id);
            try converged_arm.append(gpa, done_jump);
        }
        if (cond_arm) {
            const rewrite_in_then = body_info.slot == .then_body;
            // Re-read the peer arm (yield splicing may have rewritten the same owner's
            // other arm; fetch contents live).
            const cond_extra_idx = dataOf(sema, owner).pl_op.payload;
            const air_view = airViewOf(sema);
            const peer_cond_extra = air_view.extraData(Air.CondBr, cond_extra_idx);
            var other_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer other_arm.deinit(gpa);
            const other_arm_handle: BodyRef = if (rewrite_in_then)
                borrowBody(
                    sema,
                    peer_cond_extra.end + peer_cond_extra.data.then_body_len,
                    peer_cond_extra.data.else_body_len,
                )
            else
                borrowBody(sema, peer_cond_extra.end, peer_cond_extra.data.then_body_len);
            try other_arm.appendSlice(gpa, other_arm_handle.get());
            const new_extra = try sema.addExtra(Air.CondBr{
                .then_body_len = @intCast(if (rewrite_in_then) converged_arm.items.len else other_arm.items.len),
                .else_body_len = @intCast(if (rewrite_in_then) other_arm.items.len else converged_arm.items.len),
                .branch_hints = peer_cond_extra.data.branch_hints,
            });
            try sema.air_extra.ensureUnusedCapacity(gpa, converged_arm.items.len + other_arm.items.len);
            if (rewrite_in_then) {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(converged_arm.items));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(other_arm.items));
            } else {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(other_arm.items));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(converged_arm.items));
            }
            setPayload(sema, owner, new_extra);
        } else if (body_info.slot == .try_body) {
            // Write back try (operand kept as-is; body takes the converged sequence).
            const try_extra = dataOf(sema, owner).pl_op;
            const new_extra = try sema.addExtra(Air.Try{ .body_len = @intCast(converged_arm.items.len) });
            try sema.air_extra.ensureUnusedCapacity(gpa, converged_arm.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(converged_arm.items));
            dataPtrOf(sema, owner).pl_op = .{
                .operand = try_extra.operand, .payload = new_extra,
            };
        } else if (body_info.slot == .case_body or body_info.slot == .switch_else) {
            // Write back switch (helper rebuilds wholesale; yield splicing may have
            // rewritten the same owner's other arms, the rebuild reads the current payload).
            try switchRewrite(sema, owner, body_info.slot, body_info.aux_data, converged_arm.items);
        } else {
            const new_extra = try sema.addExtra(Air.Block{ .body_len = @intCast(converged_arm.items.len) });
            try sema.air_extra.ensureUnusedCapacity(gpa, converged_arm.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(converged_arm.items));
            setPayload(sema, owner, new_extra);
        }
    }
    // Assemble the main body (orig in original order; z_yield expanded in place into
    // suspend sequences; ret expanded in place into completion sequences; spill stores
    // immediately after defs; resume head loads pre-inserted after R labeling).
    var z_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_main.deinit(gpa);
    // Keep passthrough (args/dbg/err_trace stay in the main body; isomorphic with comp's
    // top_kept discipline).
    for (orig_body.items) |inst| {
        const member_tag = tagOf(sema, inst);
        switch (member_tag) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index =>
                try z_main.append(gpa, inst),
            else => {},
        }
    }
    // Land the prologue first (the dispatch addend base=labeladdr(0) is a forward
    // reference, labeled after dispatch lands. Entry dispatch jumps [label 0, R..];
    // label 0 is the first section label after dispatch - dispatch is a terminator, so
    // a label must follow (otherwise straight-line bodies land in an already-terminated
    // block, LLVM no-BB). First entry jumps to label 0 via dispatch (pc=0), resume jumps
    // to R; no fall-through.)
    const z_entry_label = try writer.appendZLabel(0);
    try z_main.appendSlice(gpa, &.{ casted_idx, pc_ptr_idx, base_idx });
    try z_main.appendSlice(gpa, param_loads.items);
    if (result_ptr_ref != null) try z_main.appendSlice(gpa, &result_ptr_insts);
    // plant var framing: alloc slot pointers (derived at entry - casted dominates the
    // whole function; frame memory is persistent, surviving across resumes; assembly
    // skips the original alloc instructions, the walker swaps everything to these pointers).
    var alloc_ptr_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty;
    defer alloc_ptr_of.deinit(gpa);
    for (alloc_defs.items) |alloc_def| {
        const alloc_ptr_ty = dataOf(sema, alloc_def).ty;
        const alloc_ref = Air.internedToRef(alloc_ptr_ty.toIntern());
        const field = alloc_slot_of.get(alloc_def).?;
        const alloc_slot_ptr = try writer.appendFieldPtr(alloc_ref, casted_idx.toRef(), field);
        try z_main.append(gpa, alloc_slot_ptr);
        try alloc_ptr_of.put(gpa, alloc_def, alloc_slot_ptr);
    }
    // Entry zone: [pc load, intcast, add, indirectbr] (dispatch; immediately followed
    // by the first label, label 0).
    _ = z_base_addr;
    try z_main.appendSlice(gpa, &.{
        dispatch.pc_idx, dispatch.pc_wide_idx, dispatch.jump_target_idx, dispatch.dispatch_idx,
    });
    try z_main.append(gpa, z_entry_label);
    // Expand orig in place (straight-line suspend points one by one: numbers from
    // resume_id_of, chains synthesized live).
    for (orig_body.items) |inst| {
        const member_tag = tagOf(sema, inst);
        switch (member_tag) {
            // Already passed through.
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => continue,
            .alloc => continue, // plant var framing: original instructions deleted, users
            // redirected to entry-derived slot pointers
            .z_yield => {
                const resume_id = resume_id_of.get(inst) orelse return todo(null, "plant-yield-mismatch");
                // Synthesize the suspend chain live (one set per point: R numbers differ;
                // definition points land in the main body before use points).
                const z_resume_addr = try writer.appendZLabelAddr(resume_id, usize_ref);
                const z_pc_offset = try writer.appendSub(z_resume_addr.toRef(), base_idx.toRef());
                const z_pc_offset32 = try writer.appendTrunc(u32_ref, z_pc_offset.toRef());
                const z_pc_store = try writer.appendStore(pc_ptr_idx.toRef(), z_pc_offset32.toRef());
                // Unified suspend exit (suspends store pc then jump to the unified tail to
                // return). Straight-line R exits take the static direct jump (same as above).
                const z_exit_jump = try writer.appendZBr(z_exit_id);
                try z_main.appendSlice(gpa, &.{ z_resume_addr, z_pc_offset, z_pc_offset32, z_pc_store, z_exit_jump });
                // Land the R label (following z_br in the same body; LLVM continue rule
                // enters R's BB).
                const z_resume_label = try writer.appendZLabel(resume_id);
                try z_main.append(gpa, z_resume_label);
                // resume head loads emitted once for shared use (see plantEmitResumeHead; the merge set
                // is always empty for straight-line shapes).
                const yield_matcher: ?ZYieldMat =
                    yieldMatOf(&yield_defs, task_ty_opt, inst, task_arg.toRef());
                if (!try plantEmitResumeHead(
                    pt, &writer, frame_ptr_ref, frame_ref, u32_ptr_ref, z_frame_field_pc,
                    &spill_ty_of, &spill_slot_of, spill_edges.items, &z_load_material_of, &z_merge_userset,
                    resume_id, &z_main, yield_matcher, &yield_defs, &z_resume_load,
                )) return false;
            },
            .ret, .ret_safe => {
                // Completion sequence: result store (non-void R) + indirect jump to
                // completion (ret keeps only the single tail instruction of the main body:
                // before ret, indirect_jump to ldone first, then land the labeled ret).
                // ret directly referencing a spill def (`return x` shape): merge triple first,
                // the store takes the fresh ref (the walker rewrites only ret's own operands;
                // the copied-out result_store must sync the fresh key, otherwise it dangles on
                // the old def).
                var ret_value_ref: Air.Inst.Ref = dataOf(sema, inst).un_op;
                for (spill_edges.items) |spill_edge| {
                    if (spill_edge.user != inst) continue;
                    if (z_merge_userset.contains(spill_edge.user)) {
                        const merge_material = try plantEmitMergeLoad(
                            pt, &writer, casted_idx, &spill_ty_of, &spill_slot_of, spill_edge.def,
                        );
                        try z_main.appendSlice(gpa, &.{ merge_material.slot_ptr, merge_material.value });
                        try z_merge_load.put(gpa, .{ .user = spill_edge.user, .def = spill_edge.def }, merge_material.value);
                        ret_value_ref = merge_material.value.toRef();
                    } else if (z_resume_load.get(.{ .user = inst, .def = spill_edge.def })) |resume_load| {
                        // R-region edge (`return x` directly referencing a cross-suspend value):
                        // resume head's current load already landed in the main body (yield assembles
                        // before ret, plantEmitResumeHead ran first), so sync the fresh key directly;
                        // a miss means a same-segment operand, as-is is legal.
                        ret_value_ref = resume_load.toRef();
                    }
                }
                if (result_ptr_ref) |result_ptr| {
                    const result_store = try writer.appendStore(result_ptr, ret_value_ref);
                    try z_main.append(gpa, result_store);
                }
                // Static direct jump to done (definition point precedes use points; ldone
                // labeled at the tail).
                const z_done_jump = try writer.appendZBr(z_done_id);
                try z_main.append(gpa, z_done_jump);
            },
            else => {
                // Merge placement (merge-set use points: currently-load before the use point;
                // multiple defs of the same user each get one triple).
                for (spill_edges.items) |spill_edge| {
                    if (spill_edge.user != inst) continue;
                    if (!z_merge_userset.contains(spill_edge.user)) continue;
                    const merge_material = try plantEmitMergeLoad(
                        pt, &writer, casted_idx, &spill_ty_of, &spill_slot_of, spill_edge.def,
                    );
                    try z_main.appendSlice(gpa, &.{ merge_material.slot_ptr, merge_material.value });
                    try z_merge_load.put(gpa, .{ .user = spill_edge.user, .def = spill_edge.def }, merge_material.value);
                }
                // The unified-exit tail always sits at the end (no line break after top-level
                // cond/switch/loop - LLVM genBody already relaxed the truncator criterion;
                // the cursor always rests at terminated arm ends).
                try z_main.append(gpa, inst);
                // spill stores immediately after defs.
                if (z_store_material.get(inst)) |store_material| try z_main.appendSlice(gpa, &.{ store_material.slot_ptr, store_material.value });
            },
        }
    }
    // Unified exit tail (main body tail; true termination): DONE first - fall-off
    // (completing without suspending; void implicit return / control tails passing
    // through) is done, semantics always right; non-void missing return is
    // upstream-illegal and never reaches here. [z_label(DONE), ret.done] is the sole
    // completion return point; [z_label(EXIT), ret.yielded] is the sole suspend return
    // point (order swap does not affect jumps).
    const z_done_label = try writer.appendZLabel(z_done_id);
    const z_done_ret = try writer.appendRet(done_ref);
    const z_exit_label = try writer.appendZLabel(z_exit_id);
    const z_yield_ret = try writer.appendRet(yielded_ref);
    try z_main.appendSlice(gpa, &.{ z_done_label, z_done_ret, z_exit_label, z_yield_ret });
    try writer.setMainBody(z_main.items);
    // Ancestor-region materialization (last body rewrites; the walker below needs every
    // merge key in place). Runs after the main body is written, so the prologue slot
    // pointers it references are already landed.
    if (!try plantEmitRegionPatches(
        pt,
        &writer,
        sema,
        &survey,
        region_patches.items,
        casted_idx,
        &spill_ty_of,
        &spill_slot_of,
        &z_merge_load,
    )) return false;
    // walker rewrite (all appends finished, slices stable): void edges -> void_value;
    // spill edges -> resume head loads; param rewriting done before the narrow gate (arg->load).
    {
        var edge_walker = RefWalker{ .sema = sema };
        for (void_users.items) |void_edge| {
            const result = try edge_walker.visit(void_edge.user,
                .{ .replace = .{ .old = void_edge.def, .new = .void_value } });
            if (!result.ok) return false;
        }
        for (spill_edges.items) |spill_edge| {
            // Merge keys first (currently-load triple before the use point; multiple defs
            // of the same user each get their own key and value).
            if (z_merge_load.get(.{ .user = spill_edge.user, .def = spill_edge.def })) |merge_load| {
                const result = try edge_walker.visit(spill_edge.user,
                    .{ .replace = .{ .old = spill_edge.def, .new = merge_load.toRef() } });
                if (!result.ok) return false;
                continue;
            }
            // resume head keys second (multiple cross-segment edges of the same def each stay
            // exact; z_load_material_of's last-write-wins is unusable, see above).
            if (z_resume_load.get(.{ .user = spill_edge.user, .def = spill_edge.def })) |resume_load| {
                const result = try edge_walker.visit(spill_edge.user,
                    .{ .replace = .{ .old = spill_edge.def, .new = resume_load.toRef() } });
                if (!result.ok) return false;
                continue;
            }
            return false; // R-region edges must pass through resume head currently-loading;
            // reaching here means missed assembly, clean reject (theoretically unreachable).
        }
        // plant var framing: swap all alloc users to entry-derived slot pointers (alloc
        // instructions are in no body anymore).
        for (alloc_defs.items) |alloc_def| {
            const alloc_slot_ptr = alloc_ptr_of.get(alloc_def).?;
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |inst_idx| {
                const user_inst: Air.Inst.Index = @enumFromInt(inst_idx);
                if (user_inst == alloc_def) continue;
                // Abandoned slots are not body members (see CfgSurvey.isLive).
                if (!survey.isLive(user_inst)) continue;
                const result = try edge_walker.visit(user_inst, .{ .find = alloc_def });
                if (!result.ok) {
                    return false;
                }
                if (!result.found) continue;
                const outcome = try edge_walker.visit(user_inst,
                    .{ .replace = .{ .old = alloc_def, .new = alloc_slot_ptr.toRef() } });
                if (!outcome.ok) return false;
            }
        }
    }

    // Register the frame type (used by spawn / compositor inlined child frames; callers
    // skip unregistered callees). func + owner_nav dual keys (same as z_fn_user_ret_types;
    // body time may look up from either path).
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const owner_nav = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(owner_nav)), frame_ty.toIntern()) catch {};
    }

    log.debug("leaf {} lowered: plant-ok", .{func_index});
    return true;
}

// ==== Part 9: comp small helpers (compChildCall/maxUnionTy/...) ====
/// Synthesize a compositor child call (callee + owned user args + the hidden triple;
/// params share the source with inner).
fn compChildCall(
    pt: Zcu.PerThread,
    sema: *Sema,
    writer: *LowerWriter,
    callee: Air.Inst.Ref,
    users: []const Air.Inst.Ref,
    task_ref_arg: Air.Inst.Ref,
    child_result_ref: Air.Inst.Ref,
    null_ref_arg: Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    const gpa = pt.zcu.gpa;
    const new_args_count: usize = users.len + z_hidden_param_count;
    const call_pay = try sema.addExtra(Air.Call{ .args_len = @intCast(new_args_count) });
    try sema.air_extra.ensureUnusedCapacity(gpa, new_args_count);
    for (users) |user| sema.air_extra.appendAssumeCapacity(@intFromEnum(user));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(task_ref_arg));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(child_result_ref));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(null_ref_arg));
    return writer.appendInstIndex(.{ .tag = .call, .data = .{ .pl_op = .{
        .operand = callee, .payload = call_pay,
    } } });
}


/// Cross-segment reference check: an in-segment inst's data refs may point only at (1)
/// same-segment defs (map remap), (2) main-body passthrough insts (arg/dbg etc.), (3)
/// interned constants/globals (no inst index). Pointing at another segment's def
/// (= surviving across 1+ z_calls) -> true (reject). T7a gates body shapes on data
/// inlining; refs live only in data.

/// Expand the pure-forwarding compositor. Body shape = [3 hidden args, dbg passthrough,
/// z_callxK, ret]; comp R and callee R are always void; user params / ordinary code /
/// ordinary calls / multi-segment other shapes rejected. Each z_call takes dual blocks
/// (drive = child-frame reset + param stores + first call / resume = re-call, dispatch_ids 2i /
/// 2i+1); done chains via br to the next drive, ending with final ret.done. Dispatch /
/// address deltas use the same machine as leaf. true on success; false on shape mismatch
/// (caller skips, leftover markers preserve the baseline). union slots take max sizing
/// (child/result single-slot sharing rule: largest size wins, ties broken by larger
/// alignment).
    // Post-segment store targets must be the Sema result chain (bitcast<-
    // optional_payload<-result_arg; cloning always swaps in a fresh dest, semantics
    // conserved). Other store shapes -> the join path. Read-only, zero mutation; may
    // return false at gate time.
    fn destIsResultChain(sema: *const Sema, dest_ref: Air.Inst.Ref, result_arg: ?Air.Inst.Index) bool {
        const result = result_arg orelse return false;
        const dest_idx = dest_ref.toIndexAllowNone() orelse return false;
        // Live reads per use (the enclosing pass keeps appending; *const Sema already
        // forbids growth here, live reads make it structural - R5).
        if (tagOf(sema, dest_idx) != .bitcast) return false;
        const mid_inst = dataOf(sema, dest_idx).ty_op.operand.toIndexAllowNone() orelse return false;
        if (tagOf(sema, mid_inst) != .optional_payload) return false;
        const source = dataOf(sema, mid_inst).ty_op.operand.toIndexAllowNone() orelse
            return false;
        return source == result;
    }
fn maxUnionTy(current: ?Type, candidate: Type, zcu: *const Zcu) Type {
    const ty = current orelse return candidate;
    const candidate_size = candidate.abiSize(zcu);
    const ty_size = ty.abiSize(zcu);
    if (candidate_size == ty_size) {
        const candidate_align = candidate.abiAlignment(zcu).toByteUnits() orelse 0;
        const ty_align = ty.abiAlignment(zcu).toByteUnits() orelse 0;
        if (candidate_align > ty_align) return candidate;
        return ty;
    }
    if (candidate_size > ty_size) return candidate;
    return ty;
}

/// plant-comp pure-data instruction predicate (no side effects + no control + non-call;
/// store/calls/control flow all excluded). Pre/post segment placement differs
/// semantically (pre segments run once on first entry, post segments recompute on every
/// completion - pure hence idempotent); the predicate is shared. Pure-decoration
/// dbg_stmt/empty always included (Sema emits per statement, present in both straight
/// segments and arms; same set as isSegTop).
fn compPureData(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .load,
        .add, .add_safe, .add_optimized, .add_wrap, .add_sat,
        .sub, .sub_safe, .sub_optimized, .sub_wrap, .sub_sat,
        .mul, .mul_safe, .mul_optimized, .mul_wrap, .mul_sat,
        .div_trunc, .div_trunc_optimized, .div_floor, .div_floor_optimized,
        .div_exact, .div_exact_optimized, .rem, .rem_optimized, .mod, .mod_optimized,
        .shl, .shl_exact, .shr, .shr_exact, .min, .max,
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq,
        .cmp_lt_optimized, .cmp_lte_optimized, .cmp_eq_optimized,
        .cmp_gte_optimized, .cmp_gt_optimized, .cmp_neq_optimized,
        .bool_and, .bool_or, .bit_and, .bit_or, .xor, .not,
        .neg, .neg_optimized, .trunc, .intcast, .intcast_safe, .bitcast,
        // Total optional constructor (no safety check; loop-arm opt writes):
        .wrap_optional,
        // Pure optional predicates (no side effects; while-capture cond shapes):
        .is_null, .is_non_null,
        // Pure decoration (no value semantics; plant re-runs identically, zero liveness
        // impact):
        .dbg_stmt, .dbg_empty_stmt,
        => true,
        else => false,
    };
}

/// Loop-arm admission for recomputable data: compPureData plus element projections
/// (slice/aggregate derivation: no side effects, no control; the for-desugar element
/// bind is the canonical member). Kept out of compPureData so the other gates'
/// admission surface stays unchanged (same surgical split as the main scan).
fn loopArmDataOk(tag: Air.Inst.Tag) bool {
    return compPureData(tag) or switch (tag) {
        .array_elem_val, .slice_elem_val, .ptr_elem_val => true,
        else => false,
    };
}

/// Straight-line segment admission for recomputable scalar data beyond compPureData:
/// float-to-int conversion (all safety/optimize variants; mode-dependent emission, the
/// check re-runs identically per segment from spilled operands), int-to-float
/// conversion (single variant, no safety check exists) and slice-length
/// projection (pure derivation, same class as bitcast). Kept out of compPureData so the
/// other gates' admission surface stays unchanged.
fn compScalarDataOk(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .int_from_float, .int_from_float_optimized, .int_from_float_safe,
        .int_from_float_optimized_safe, .float_from_int, .slice_len,
        => true,
        else => false,
    };
}

/// Rematerialization admission for straight-line segments: recomputable pure data
/// (compPureData + compScalarDataOk) plus segment-replayed effects (var-slot stores,
/// plain calls) and pure constructors/projections. Values crossing a suspend survive
/// either spilled in frame slots (roots: marker results, params) or recomputed here
/// from reloaded operands; anything else -> reject (fail-loud). Single predicate so
/// the admission surface is spelled once; compPureData itself stays untouched for the
/// other gates. (.wrap_optional already covered by compPureData, not repeated here.)
fn compRematOk(tag: Air.Inst.Tag) bool {
    if (compPureData(tag) or compScalarDataOk(tag)) return true;
    return switch (tag) {
        .store, .store_safe, .call,
        .wrap_errunion_payload, .wrap_errunion_err,
        // Pure error-union predicates (Sema's `return <dynamic error union>` dispatch
        // reads is_non_err bare at top level; recompute-per-segment from the spilled
        // operand, same class as the optional predicates in compPureData).
        .is_err, .is_non_err,
        .ptr_add, .array_elem_val,
        // Pure element/field derivations and bit introspection: deterministic functions of
        // their operands, no side effects, no control, so a per-segment replay from reloaded
        // operands yields the identical value (the same class as ptr_add/array_elem_val). The
        // projections share one shape family - an aggregate/slice/pointer base plus an index
        // or field selector - and the element-value variants already sit in loopArmDataOk;
        // admitting them here opens the straight-line flow (slice/array/struct reads taken
        // apart in the tail, e.g. `grid[0].x`, `list.items.len`, `opt.*`).
        .clz, .ctz, .popcount, .byte_swap, .bit_reverse,
        .struct_field_val, .optional_payload_ptr,
        .ptr_elem_ptr, .ptr_elem_val, .slice_elem_ptr, .slice_elem_val,
        // Field-pointer family (earlyRetPure already admits index_0..3 for chain bodies).
        .struct_field_ptr,
        .struct_field_ptr_index_0, .struct_field_ptr_index_1,
        .struct_field_ptr_index_2, .struct_field_ptr_index_3,
        // Pointer predicates (optional variants live in compPureData).
        .is_null_ptr, .is_non_null_ptr,
        // Slice construction (ptr+len from an array pointer): pure ty_op derivation, no
        // side effects, no control; re-running it per segment from an identical operand
        // yields an identical value (same class as ptr_add/array_elem_val). Segments see
        // it as a computed z_call argument source once Sema keeps the arg prefix in flow.
        .array_to_slice,
        // Aggregate construction (struct/array/vector literal from operands, the anon
        // struct built for a call argument being the canonical member): pure, no control,
        // deterministic per-segment replay from the same operands (same class as the
        // projections above; elements live in the extra table, the operand walker covers
        // them).
        .aggregate_init,
        // Union tag read (the projection feeding a switch on a union value): pure, no control,
        // deterministic from the same operand -- same class as the projections above. The union
        // value is either spilled (aggregate admission covers it) or recomputed from operands.
        .get_union_tag,
        => true,
        else => false,
    };
}

// ==== Part 10: early-exit family (ZEarlyExit/earlyRetOf/catchOf/...) ====
/// early-exit: recognize the single early block before the first station (read-only,
/// zero mutation; other shapes -> null, the gate rejects as-is). Shape: void block
/// [not? + cond], cond = not(arg)/arg (a user param), then = ret constant (+dbg, other
/// shapes rejected), else = br out of the block (+dbg).
const ZEarlyExit = struct {
    block: Air.Inst.Index,
    param_ordinal: u32, // param ordinal (field=param_idx, pc takes 0; isomorphic with prologue)
    arg_ty: Type,
    is_not: bool,
    ret_payload: Air.Inst.Ref, // ret constant; .void_value on void early exit
};
fn earlyExitOf(
    sema_mut: *Sema,
    block: Air.Inst.Index,
    main_body: []const Air.Inst.Index,
    user_count: u32,
) ?ZEarlyExit {
    // Const shadow: survey reads stay compiler-checked; sema_mut serves the single resolveValue below.
    const sema: *const Sema = sema_mut;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, datas[@intFromEnum(block)].ty_pl.payload);
    const block_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
    var effective: [2]Air.Inst.Index = undefined;
    var effective_count: usize = 0;
    var eff_scan = block_body.cursor();
    while (eff_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (effective_count >= 2) {
            return null;
        }
        effective[effective_count] = member;
        effective_count += 1;
    }
    if (effective_count == 0) {
        return null;
    }
    const cond_inst = effective[effective_count - 1];
    if (tags[@intFromEnum(cond_inst)] != .cond_br) {
        return null;
    }
    const cond_op = datas[@intFromEnum(cond_inst)].pl_op.operand;
    var is_not = false;
    var arg_idx: Air.Inst.Index = undefined;
    if (effective_count == 2) {
        const not_inst = effective[0];
        if (tags[@intFromEnum(not_inst)] != .not) {
            return null;
        }
        if ((cond_op.toIndexAllowNone() orelse return null) != not_inst) {
            return null;
        }
        arg_idx = datas[@intFromEnum(not_inst)].ty_op.operand.toIndexAllowNone() orelse return null;
        is_not = true;
    } else {
        arg_idx = cond_op.toIndexAllowNone() orelse return null;
    }
    if (tags[@intFromEnum(arg_idx)] != .arg) {
        return null;
    }
    var param_idx: u32 = 0;
    for (main_body) |body_member| {
        if (tags[@intFromEnum(body_member)] != .arg) continue;
        param_idx += 1;
        if (body_member == arg_idx) break;
    } else return null;
    if (param_idx > user_count) {
        return null;
    } // Non-user param (hidden param) -> reject
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(cond_inst)].pl_op.payload);
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_body = borrowBody(
        sema,
        cond_extra.end + cond_extra.data.then_body_len,
        cond_extra.data.else_body_len,
    );
    var ret_operand: ?Air.Inst.Ref = null;
    var ret_scan = then_body.cursor();
    while (ret_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (ret_operand != null) {
            return null;
        }
        if (tag != .ret and tag != .ret_safe) {
            return null;
        }
        ret_operand = datas[@intFromEnum(member)].un_op;
    }
    const ret_val = ret_operand orelse {
        return null;
    };
    if (ret_val != .void_value) {
        if ((sema_mut.resolveValue(ret_val) catch return null) == null) {
            return null;
        }
    }
    var found_br = false;
    var br_scan = else_body.cursor();
    while (br_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (found_br) {
            return null;
        }
        if (tag != .br) {
            return null;
        }
        if (datas[@intFromEnum(member)].br.block_inst != block) {
            return null;
        }
        found_br = true;
    }
    if (!found_br) {
        return null;
    }
    return .{
        .block = block,
        .param_ordinal = param_idx,
        .arg_ty = datas[@intFromEnum(arg_idx)].arg.ty.toType(),
        .is_not = is_not,
        .ret_payload = ret_val,
    };
}

/// Build the reachable-body-member set (main_body + container children DFS; lets comp gates
/// filter orphan references when scanning). Orphans (Sema inlining leftovers like br:
/// after `break :blk value` inlines the value, the br instruction stays in flat but in no
/// body list) are not true use points - full flat scans would wrongly reject
/// cross-segment defs referenced by orphans (bnd-nested-block proves it: an orphan br
/// operand = a segment mul). assertChildren covers blocks/cond/loop/try/dbg_inline; switch
/// arms under-covered (comp admits switch-less containers; later shapes cover).
fn reachableSet(
    sema: *const Sema,
    main_body: []const Air.Inst.Index,
    set: *std.AutoHashMapUnmanaged(Air.Inst.Index, void),
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var bodies: std.ArrayListUnmanaged([]const Air.Inst.Index) = .empty;
    defer bodies.deinit(gpa);
    try bodies.append(gpa, main_body);
    var body_idx: usize = 0;
    // BFS worklist: bodies grows inside the loop, so the bound is re-read every round
    // (a for-range would snapshot the initial length).
    while (body_idx < bodies.items.len) : (body_idx += 1) {
        const tags = sema.air_instructions.items(.tag);
        for (bodies.items[body_idx]) |inst| {
            try set.put(gpa, inst, {});
            // Expand switch arms (comp switch container; assertChildren fixed slots cannot
            // hold multiple arms).
            const inst_tag = tags[@intFromEnum(inst)];
            if (inst_tag == .switch_br or inst_tag == .loop_switch_br) {
                const switch_view = airViewOf(sema);
                const unwrapped_switch = switch_view.unwrapSwitch(inst);
                var case_iter = unwrapped_switch.iterateCases();
                while (case_iter.next()) |switch_case| try bodies.append(gpa, switch_case.body);
                try bodies.append(gpa, case_iter.elseBody());
                continue;
            }
            const children = assertChildren(sema, inst) orelse continue;
            if (children.count >= 1) try bodies.append(gpa, children.bodies[0]);
            if (children.count >= 2) try bodies.append(gpa, children.bodies[1]);
        }
    }
}

/// Expand early-exit containers (an `if (pred) return C;` straight-through container
/// inside comp flat segments; foundation of the container family). Shape: block body
/// minus dbg = [predicate chain..., cond_br]; cond_br then arm = [dbg*, ret constant],
/// else arm = [dbg*, br to own block]. Predicate chain = allowlisted pure-read
/// instructions (compPureData + struct-field-pointer takers); operand source constraints are
/// not self-checked: segment-def references are auto-rejected by the segment-dominance
/// gate (chain members outside the segment -> outside), .arg remaps through
/// params-take-frame (entry frame loads dominate the whole function), z_task derives
/// from the emission chain head. Expansion (LLVM native computed-goto isomorphic):
/// chain + cond land in the segment flow (the container skeleton goes
/// orphan-unreachable); cond payload rebuilt as then=[result_store?(C) + z_br(DONE)]
/// else=[z_br(CONT)], z_label(CONT) continues the line - multi-container chaining,
/// values travel result_ptr, static jumps, zero select. ret payload must be constant
/// (resolveValue non-null) or void (runtime-delivered values are other shapes).
const ZEarlyRet = struct {
    block: Air.Inst.Index,
    /// then delivered value (ret operand; .void_value for void R).
    ret_payload: Air.Inst.Ref,
    /// z_task defs referenced by the predicate chain (the emission chain head derives
    /// bitcast(task_arg) per def).
    tasks: std.ArrayListUnmanaged(Air.Inst.Index),
};

/// Nested early-return container (see nestedExitOf): the container is emitted verbatim, so a
/// value-carrying container keeps a single definition; only its nested ret is rewritten at
/// emission (rewriteNestedExit).
const NestedExit = struct {
    container: Air.Inst.Index,
};

/// Recognize safety-assertion blocks (guard blocks) (read-only, zero mutation; other
/// shapes -> false). Shape: a block wrapping a single cond, one arm a single br, the
/// other arm ending with unreach (cold-path divergence); both arms flat (no nested
/// control / no ret / no z control markers; ordinary calls allowed - outOfBounds is an
/// instance). Semantics: assertion-style guards (Sema bounds-checks take this shape;
/// user `if (x) unreachable` is isomorphic). Emitting the straight-line segment flow
/// verbatim is correct (both arms of the in-block cond form their own LLVM BBs,
/// isomorphic with catch containers; verbatim emission preserves the inner CFG; operands
/// are always Sema-adjacent (check hugs access), in-order emission keeps dominance
/// valid, with emission-order cross-checking as backstop). Mutually exclusive with
/// expansion (expansion then = ret delivery, guard arms = unreach divergence, naturally
/// disjoint).
/// Safety guard recognition, in both shapes the pass must distinguish. `allow_lead_in`
/// selects the wide shape: operand setup (pure data, the comparison) in front of the branch,
/// which the survey's normalization splices into the surrounding flow and shrinks back to
/// the narrow one before the scan runs. The scan itself accepts only the narrow shape - a
/// guard's internal references are exempted from spill registration (see inGuard), which
/// holds only while those references come from the guard's own segment. Control flow,
/// markers and memory effects stay banned in a lead-in: splicing it into the flow preserves
/// semantics only for straight-line code.
fn guardShapeOf(sema: *const Sema, block: Air.Inst.Index, allow_lead_in: bool) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(block)] != .block) return false;
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, datas[@intFromEnum(block)].ty_pl.payload);
    if (block_extra.data.body_len == 0) return false;
    if (!allow_lead_in and block_extra.data.body_len != 1) return false;
    const block_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
    for (block_body.get()[0 .. block_body.len - 1]) |lead| {
        switch (tags[@intFromEnum(lead)]) {
            .@"z_call", .@"z_yield", .@"z_spawn", .@"z_resume", .@"z_cancel",
            .ret, .ret_safe, .block, .cond_br, .loop, .switch_br, .loop_switch_br,
            .br, .call, .call_never_tail, .call_always_tail, .call_never_inline,
            .store, .store_safe,
            => return false,
            else => {},
        }
    }
    const cond = block_body.at(block_body.len - 1);
    if (tags[@intFromEnum(cond)] != .cond_br) return false;
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_body = borrowBody(
        sema,
        cond_extra.end + cond_extra.data.then_body_len,
        cond_extra.data.else_body_len,
    );
    const isBrArm = struct {
        fn check(inst_tag: []const Air.Inst.Tag, arm: []const Air.Inst.Index) bool {
            if (arm.len != 1) return false;
            return inst_tag[@intFromEnum(arm[0])] == .br;
        }
    }.check;
    const isColdArm = struct {
        fn check(inst_tag: []const Air.Inst.Tag, arm: []const Air.Inst.Index) bool {
            if (arm.len == 0) return false;
            const last_tag = inst_tag[@intFromEnum(arm[arm.len - 1])];
            if (last_tag != .unreach) return false;
            for (arm) |member| {
                switch (inst_tag[@intFromEnum(member)]) {
                    .@"z_call", .@"z_yield", .@"z_spawn", .@"z_resume", .@"z_cancel",
                    .ret, .ret_safe, .block, .cond_br, .loop, .switch_br, .loop_switch_br => return false,
                    else => {},
                }
            }
            return true;
        }
    }.check;
    const then_is_br = isBrArm(tags, then_body.get());
    const else_is_br = isBrArm(tags, else_body.get());
    if (then_is_br == else_is_br) return false; // Must have exactly one br arm (dual br / zero br ->
    // other shapes)
    if (then_is_br) return isColdArm(tags, else_body.get());
    return isColdArm(tags, then_body.get());
}

/// Narrow guard test for the scan paths (see guardShapeOf).
fn guardOf(sema: *const Sema, block: Air.Inst.Index) bool {
    return guardShapeOf(sema, block, false);
}

/// Shrink a guard to its branch: the operand setup in front of the branch is spliced into
/// the surrounding flow by the caller, which keeps a guard's references inside its own
/// segment (see guardShapeOf).
fn shrinkGuardToCond(sema: *Sema, block: Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, dataOf(sema, block).ty_pl.payload);
    if (block_extra.data.body_len <= 1) return;
    const cond = borrowBody(sema, block_extra.end, block_extra.data.body_len)
        .at(block_extra.data.body_len - 1);
    const shrunk_extra = try sema.addExtra(Air.Block{ .body_len = 1 });
    try sema.air_extra.ensureUnusedCapacity(gpa, 1);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{cond}));
    setPayload(sema, block, shrunk_extra);
}

/// Splice a wide guard's operand setup into `out` and append the shrunk guard behind it.
fn spliceGuardLeadIn(
    sema: *Sema,
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    block: Air.Inst.Index,
) Zcu.SemaError!void {
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, dataOf(sema, block).ty_pl.payload);
    const body_len = block_extra.data.body_len;
    var lead_idx: usize = 0;
    while (lead_idx < body_len - 1) : (lead_idx += 1) {
        // Re-borrow per member: appending to `out` may reallocate its own buffer, and the
        // body handle stays valid across it.
        try out.append(gpa, borrowBody(sema, block_extra.end, body_len).at(lead_idx));
    }
    try shrinkGuardToCond(sema, block);
    try out.append(gpa, block);
}

/// Decide guard-block membership (read-only): user lands in some guard body tree (block
/// body / cond / both-arm members; two flat guard levels are complete, nesting is never
/// guard). Used to skip in-segment-gate edges.
fn inGuard(sema: *const Sema, guards: []const Air.Inst.Index, user: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    for (guards) |guard| {
        const block_extra = view.extraData(Air.Block, datas[@intFromEnum(guard)].ty_pl.payload);
        const block_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
        var guard_scan = block_body.cursor();
        while (guard_scan.next()) |member| {
            if (member == user) return true;
            if (tags[@intFromEnum(member)] != .cond_br) continue;
            const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(member)].pl_op.payload);
            const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            var then_scan = then_body.cursor();
            while (then_scan.next()) |arm_member| if (arm_member == user) return true;
            const else_body = borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
            var else_scan = else_body.cursor();
            while (else_scan.next()) |arm_member| if (arm_member == user) return true;
        }
    }
    return false;
}

/// Fork predicate for single-cond wrapper blocks (read-only): true when the then arm holds
/// real code (non-dbg / non-ret). The old single-layer skip carries only bare-ret arms;
/// arms carrying real code (errdefer inline bodies) must go through expansion; the fork's
/// mutual exclusion keeps bare shapes behavior-identical.
fn thenHasBody(sema: *const Sema, cond: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(cond)] != .cond_br) return false;
    const view = airViewOf(sema);
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    var fork_scan = then_body.cursor();
    while (fork_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag) or tag == .ret or tag == .ret_safe) continue;
        return true;
    }
    return false;
}

/// Recognize a nested early-return container (read-only, zero mutation; non-shapes -> null,
/// the caller rejects as-is): a `.@"try"` whose body is the error road and ends with a ret of
/// the function's return value, with the success road carrying on outside. The allowlist is
/// the early-ret arm allowlist (pure data, stores, the ordinary call family) with suspends
/// banned: the container keeps its own control flow, but its error road must not reach a
/// station (there is no child frame to set up there). Emitting the container verbatim is what
/// keeps the value single-defined, so the delivery cannot ride earlyRetOf: its expansion
/// replaces the container and drops the else-arm operand, which loses the value, while the
/// result slot only exists during emission. The ret operand needs no type check here - a ret is
/// typed by Sema to the declared return type, which is the result slot type by construction.
fn nestedExitOf(sema: *const Sema, container: Air.Inst.Index) ?NestedExit {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(container)] != .@"try") return null;
    const data = datas[@intFromEnum(container)].pl_op.payload;
    const extra_items = sema.air_extra.items;
    // Extent check (same as assertChildren): a payload that runs off the table means the
    // instruction was retagged by an earlier rewrite, and reading through it would walk
    // recycled bytes. Rejecting is a decline, never a false admit.
    if (data >= extra_items.len) return null;
    const body_len: u32 = extra_items[data];
    if (@as(u64, data) + 1 + body_len > extra_items.len) return null;
    const body = borrowBody(sema, data + 1, body_len);
    log.debug("nested-exit candidate inst={} body_len={}", .{ @intFromEnum(container), body_len });
    var found_ret = false;
    var scan = body.cursor();
    while (scan.next()) |member| {
        if (@intFromEnum(member) >= tags.len) return null;
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (tag == .ret or tag == .ret_safe) {
            if (found_ret) return null; // one delivery road per container
            found_ret = true;
            continue;
        }
        if (found_ret) return null; // delivery must end the body
        if (tag == .@"z_call" or tag == .z_yield or tag == .z_spawn or tag == .z_resume or
            tag == .z_cancel) return null;
        if (!nestedExitDataOk(tag) and tag != .store and tag != .store_safe and
            tag != .call and tag != .call_never_tail and tag != .call_always_tail and
                tag != .call_never_inline)
        {
            log.debug("nested-exit decline tag={s} member={}", .{ @tagName(tag), @intFromEnum(member) });
            return null;
        }
    }
    if (!found_ret) return null;
    return .{ .container = container };
}

/// Nested early-return body admission (see nestedExitOf): the early-ret allowlist plus the
/// error-union plumbing a fallible-call road is made of - the try body unwraps the error it
/// delivers. Kept out of compPureData so the other gates' admission surface stays unchanged
/// (same surgical split as loopArmDataOk / compScalarDataOk).
fn nestedExitDataOk(tag: Air.Inst.Tag) bool {
    return earlyRetPure(tag) or switch (tag) {
        .unwrap_errunion_err,
        .unwrap_errunion_payload,
        .wrap_errunion_err,
        .wrap_errunion_payload,
        .is_err,
        .is_non_err,
        // Valueless error-trace bookkeeping: every other survey gate already walks past it
        // (isSegTop), so emitting it inside the container body changes nothing.
        .save_err_return_trace_index,
        => true,
        else => false,
    };
}

/// Early-exit container predicate-chain allowlist (read-only; RefWalker already covers
/// operand visits, remap safe).
fn earlyRetPure(tag: Air.Inst.Tag) bool {
    return compPureData(tag) or switch (tag) {
        .struct_field_ptr_index_0,
        .struct_field_ptr_index_1,
        .struct_field_ptr_index_2,
        .struct_field_ptr_index_3,
        => true,
        else => false,
    };
}

/// Validate an early-exit container (read-only, zero mutation; non-shapes -> null, the
/// caller rejects as-is). The block body borrows stay inside this function, stable with zero
/// appends. tasks collection: defs in the chain referencing z_tasks (deduped; copied
/// owned, caller deinits).
fn earlyRetOf(
    sema_mut: *Sema,
    block: Air.Inst.Index,
    z_tasks: []const Air.Inst.Index,
) Zcu.SemaError!?ZEarlyRet {
    // Const shadow: survey reads stay compiler-checked; sema_mut serves the single resolveValue below.
    const sema: *const Sema = sema_mut;
    const gpa = sema.gpa;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(block)] != .block) return null;
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, datas[@intFromEnum(block)].ty_pl.payload);
    const block_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
    if (block_body.len == 0) return null;
    const cond = block_body.at(block_body.len - 1);
    if (tags[@intFromEnum(cond)] != .cond_br) return null;
    // Validate both arms first (before tasks collection; zero allocation, zero leak;
    // then = ret constant / else = br to own block).
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_body = borrowBody(
        sema, cond_extra.end + cond_extra.data.then_body_len, cond_extra.data.else_body_len,
    );
    var ret_operand: ?Air.Inst.Ref = null;
    var then_code_count: usize = 0; // then real-code count (errdefer inline bodies; always 0 for
    // bare-ret shapes)
    var ret_scan = then_body.cursor();
    while (ret_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (tag == .ret or tag == .ret_safe) {
            if (ret_operand != null) return null;
            ret_operand = datas[@intFromEnum(member)].un_op;
            continue;
        }
        if (ret_operand != null) return null; // Delivery must end the arm (no real code after ret)
        // then real-code allowlist (errdefer inline bodies / err trace write chains):
        // pure data + store(_safe) + the ordinary call family; markers (suspends) banned
        // from arms - the expansion zone is an R-road re-run section with no dispatch
        // load-bearing.
        if (tag == .@"z_call" or tag == .z_yield or tag == .z_spawn or tag == .z_resume or
            tag == .z_cancel) return null;
        if (!earlyRetPure(tag) and tag != .store and tag != .store_safe and
            tag != .call and tag != .call_never_tail and tag != .call_always_tail and
                tag != .call_never_inline) return null;
        then_code_count += 1;
    }
    const ret_val = ret_operand orelse return null;
    if (ret_val != .void_value) {
        if ((sema_mut.resolveValue(ret_val) catch return null) == null) return null;
    }
    var found_br = false;
    var ebr_scan = else_body.cursor();
    while (ebr_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (found_br) return null;
        if (tag != .br) return null;
        if (datas[@intFromEnum(member)].br.block_inst != block) return null;
        found_br = true;
    }
    if (!found_br) return null;
    // Predicate-chain allowlist + z_task reference collection (the allowlist is the only
    // failure point; deinit then null, zero leak).
    var tasks: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer tasks.deinit(gpa);
    var chain_scan = block_body.range(0, block_body.len - 1);
    while (chain_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (!earlyRetPure(tag)) {
            tasks.deinit(gpa);
            return null;
        }
        // Collect in-chain z_task references (derivation source for the emission chain
        // head; RefWalker find fetches live, stable with zero appends).
        var walker = FindWalker{ .sema = sema };
        for (z_tasks) |task| {
            const outcome = try walker.visit(member, .{ .find = task });
            if (!outcome.ok) return null;
            if (!outcome.found) continue;
            var duplicate = false;
            for (tasks.items) |entry| if (entry == task) {
                duplicate = true;
                break;
            };
            if (!duplicate) try tasks.append(gpa, task);
        }
    }
    // Collect in-chain z_task references from then real code the same way (they take
    // replace together at emission; the allowlist already verified data mutation safe).
    var real_scan = then_body.cursor();
    while (real_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag) or tag == .ret or tag == .ret_safe) continue;
        var walker = FindWalker{ .sema = sema };
        for (z_tasks) |task| {
            const outcome = try walker.visit(member, .{ .find = task });
            if (!outcome.ok) return null;
            if (!outcome.found) continue;
            var duplicate = false;
            for (tasks.items) |entry| if (entry == task) {
                duplicate = true;
                break;
            };
            if (!duplicate) try tasks.append(gpa, task);
        }
    }
    // Keep then real code from escaping (isomorphic with segment-gate (1)): after
    // expansion the real code lands inside the R-road then arm; its SSA defs must not
    // leave the arm (store/call effects travel memory/globals; dbg use points exempted,
    // same as the segment gate). RefWalker never enters container bodies - off-body
    // top-level use points fully covered (!ok explicitly rejects); nested-region use
    // points belong to their container gates / self-check assertions. False rejects (orphan
    // references) acceptable, false admits never.
    if (then_code_count > 0) {
        var cover_scan = then_body.cursor();
        while (cover_scan.next()) |member| {
            const tag = tags[@intFromEnum(member)];
            if (isDbgDecoration(tag) or tag == .ret or tag == .ret_safe) continue;
            var walker = FindWalker{ .sema = sema };
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |cursor| {
                const user: Air.Inst.Index = @enumFromInt(cursor);
                if (user == member) continue;
                var in_arm = false;
                var fellow_scan = then_body.cursor();
                while (fellow_scan.next()) |fellow| if (fellow == user) {
                    in_arm = true;
                    break;
                };
                if (in_arm) continue;
                const outcome = try walker.visit(user, .{ .find = member });
                if (!outcome.ok) return null;
                if (!outcome.found) continue;
                switch (tags[@intFromEnum(user)]) {
                    .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                    else => return null,
                }
            }
        }
    }
    return .{ .block = block, .ret_payload = ret_val, .tasks = tasks };
}

/// Recognize catch containers (bnd-try-yield: try/catch expressions flattened into a
/// container - body = ordinary fallible call + is_non_err + cond_br two-road convergence
/// (then takes the payload, else writes err trace then the catch default), both arms br
/// valued out of the container; no suspends, no z_call. After recognition the container
/// emits as-is (entry zone); the container result (block value) rides frame slots across
/// suspends (value/setup spill registration reused, zero new machinery). Other shapes ->
/// false, zero mutation.
fn catchOf(sema: *const Sema, block: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const payload = datas[@intFromEnum(block)].ty_pl.payload;
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, payload);
    if (block_extra.data.body_len < 3) return false;
    const container_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
    // The body must end with cond_br; body scan allowlists + exactly one ordinary
    // call / is_non_err.
    const cond = container_body.at(container_body.len - 1);
    if (tags[@intFromEnum(cond)] != .cond_br) return false;
    var call_inst: Air.Inst.Index = undefined;
    var call_count: u32 = 0;
    var err_count: u32 = 0;
    var cont_scan = container_body.cursor();
    while (cont_scan.next()) |member| {
        switch (tags[@intFromEnum(member)]) {
            .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                call_count += 1;
                call_inst = member;
            },
            .is_non_err => err_count += 1,
            .dbg_stmt, .dbg_empty_stmt, .cond_br, .save_err_return_trace_index => {},
            else => return false,
        }
    }
    if (call_count != 1 or err_count != 1) return false;
    // is_non_err judges the call directly; the cond_br operand judges is_non_err directly.
    const cond_operand = datas[@intFromEnum(cond)].pl_op.operand.toIndex() orelse return false;
    if (tags[@intFromEnum(cond_operand)] != .is_non_err) return false;
    if (datas[@intFromEnum(cond_operand)].un_op.toIndex() != call_inst) return false;
    // Read both arms (then/else body index tables).
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_body = borrowBody(
        sema, cond_extra.end + cond_extra.data.then_body_len, cond_extra.data.else_body_len,
    );
    if (then_body.len == 0 or else_body.len == 0) return false;
    // then arm: at most unwrap_errunion_payload + tail br (valued, target = blk).
    const then_tail = then_body.at(then_body.len - 1);
    if (tags[@intFromEnum(then_tail)] != .br) return false;
    if (datas[@intFromEnum(then_tail)].br.block_inst != block) return false;
    if (datas[@intFromEnum(then_tail)].br.operand == .none) return false;
    var terr_scan = then_body.range(0, then_body.len - 1);
    while (terr_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (tag == .unwrap_errunion_payload) {
            if (datas[@intFromEnum(member)].ty_op.operand.toIndex() != call_inst) return false;
            continue;
        }
        return false;
    }
    // else arm: err-path write chain (unwrap_errunion_err / err trace family) + tail br
    // (valued, target = blk).
    const else_tail = else_body.at(else_body.len - 1);
    if (tags[@intFromEnum(else_tail)] != .br) return false;
    if (datas[@intFromEnum(else_tail)].br.block_inst != block) return false;
    if (datas[@intFromEnum(else_tail)].br.operand == .none) return false;
    var saw_err_unwrap = false;
    var err_scan = else_body.range(0, else_body.len - 1);
    while (err_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (tag == .unwrap_errunion_err) {
            if (datas[@intFromEnum(member)].ty_op.operand.toIndex() != call_inst) return false;
            saw_err_unwrap = true;
            continue;
        }
        if (tag == .save_err_return_trace_index or tag == .err_return_trace or
            tag == .struct_field_ptr_index_0 or tag == .struct_field_ptr_index_1 or
            tag == .store or tag == .store_safe or tag == .bitcast)
        {
            continue;
        }
        return false;
    }
    if (!saw_err_unwrap) return false;
    return true;
}

/// A return-dispatch tail: Sema's lowering of `return <dynamic error union value>`
/// (the return-of-maybe-error path emits a bare cond over is_non_err whose both arms
/// return the value itself; the error road runs ordinary calls first, the returnError
/// trace fixup being the canonical member). Both roads deliver the same value, so
/// emission converges both arm rets into a join block and lets the terminal delivery
/// store the value (see rewriteRetDispatch). Read-only; null = other shapes.
const RetDispatch = struct {
    cond: Air.Inst.Index,
    likely_ret: Air.Inst.Index,
    unlikely_ret: Air.Inst.Index,
};

/// Both dispatch arm rets serve the terminal delivery (see RetDispatch): gates that
/// exempt the z_ret use point must exempt the sibling ret the same way (the admission
/// always seats the likely ret as z_ret).
fn retDispatchRetOf(survey: *const PlantSurvey, user: Air.Inst.Index) bool {
    const dispatch = survey.ret_dispatch orelse return false;
    return user == dispatch.likely_ret or user == dispatch.unlikely_ret;
}

fn retDispatchOf(
    sema: *const Sema,
    ip: *const InternPool,
    cond: Air.Inst.Index,
    result_ty: Type,
) ?RetDispatch {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(cond)] != .cond_br) return null;
    const check_idx = datas[@intFromEnum(cond)].pl_op.operand.toIndexAllowNone() orelse return null;
    if (tags[@intFromEnum(check_idx)] != .is_non_err) return null;
    const value_ref = datas[@intFromEnum(check_idx)].un_op;
    const value_idx = value_ref.toIndexAllowNone() orelse return null;
    // The delivered value must be the error-union result itself (emission stores it
    // into the result slot on both roads).
    if (airViewOf(sema).typeOf(value_ref, ip).toIntern() != result_ty.toIntern()) return null;
    const view = airViewOf(sema);
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_body = borrowBody(
        sema, cond_extra.end + cond_extra.data.then_body_len, cond_extra.data.else_body_len,
    );
    // Exactly one terminal ret(value) per arm; ordinary calls live on one road only
    // (the error road's trace fixup); nothing else.
    const arms = [_]BodyRef{ then_body, else_body };
    var rets = [_]?Air.Inst.Index{ null, null };
    var calls = [_]bool{ false, false };
    for (arms, 0..) |arm, arm_idx| {
        var seen_ret = false;
        var scan = arm.cursor();
        while (scan.next()) |member| {
            if (seen_ret) return null; // Delivery closes its road
            const tag = tags[@intFromEnum(member)];
            if (isDbgDecoration(tag)) continue;
            if (tag == .ret or tag == .ret_safe) {
                if (datas[@intFromEnum(member)].un_op.toIndexAllowNone() != value_idx) return null;
                rets[arm_idx] = member;
                seen_ret = true;
                continue;
            }
            switch (tag) {
                .call, .call_always_tail, .call_never_tail, .call_never_inline => calls[arm_idx] = true,
                else => return null,
            }
        }
    }
    if (calls[0] and calls[1]) return null;
    return .{
        .cond = cond,
        .likely_ret = rets[0] orelse return null,
        .unlikely_ret = rets[1] orelse return null,
    };
}

/// Trace-restore sibling of a return-dispatch tail (see RetDispatch): Sema brackets the
/// dispatched value with save_err_return_trace_index plus a void single-cond block that
/// writes the saved index back into the trace slot on one road. It carries no station
/// and delivers no value, so it rides the segment flow verbatim (its interior reads the
/// station only through the top-level is_non_err the cond judges - RefWalker never
/// enters container bodies, so no gate sees an interior marker use). Read-only; false =
/// other shapes (which keep the existing skip/cond_owner path).
fn traceRestoreOf(sema: *const Sema, block: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(block)] != .block) return false;
    if (datas[@intFromEnum(block)].ty_pl.ty.toType().toIntern() != .void_type) return false;
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, datas[@intFromEnum(block)].ty_pl.payload);
    if (block_extra.data.body_len != 1) return false;
    const container_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
    const cond = container_body.at(0);
    if (tags[@intFromEnum(cond)] != .cond_br) return false;
    const check_idx = datas[@intFromEnum(cond)].pl_op.operand.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(check_idx)] != .is_non_err and
        tags[@intFromEnum(check_idx)] != .is_err) return false;
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_body = borrowBody(
        sema, cond_extra.end + cond_extra.data.then_body_len, cond_extra.data.else_body_len,
    );
    // One road carries the full trace write chain (trace read + slot pointer + store),
    // the other is a bare branch-out; both arms close with br(block).
    const arms = [_]BodyRef{ then_body, else_body };
    var write_road: ?usize = null;
    for (arms, 0..) |arm, arm_idx| {
        var saw_trace = false;
        var saw_field = false;
        var saw_store = false;
        var closed = false;
        var scan = arm.cursor();
        while (scan.next()) |member| {
            if (closed) return false; // Branch-out closes its road
            const tag = tags[@intFromEnum(member)];
            if (isDbgDecoration(tag)) continue;
            if (tag == .br) {
                if (datas[@intFromEnum(member)].br.block_inst != block) return false;
                closed = true;
                continue;
            }
            if (tag == .err_return_trace) {
                if (saw_trace) return false;
                saw_trace = true;
                continue;
            }
            if (tag == .struct_field_ptr_index_0) {
                if (saw_field) return false;
                const ptr_src = datas[@intFromEnum(member)].ty_op.operand.toIndexAllowNone() orelse
                    return false;
                if (tags[@intFromEnum(ptr_src)] != .err_return_trace) return false;
                saw_field = true;
                continue;
            }
            if (tag == .store or tag == .store_safe) {
                if (saw_store) return false;
                saw_store = true;
                continue;
            }
            return false;
        }
        if (!closed) return false;
        if (saw_trace or saw_field or saw_store) {
            if (!(saw_trace and saw_field and saw_store)) return false; // No partial chains
            if (write_road != null) return false;
            write_road = arm_idx;
        }
    }
    // The write must target the trace slot (the field pointer above) from a saved index:
    // anything else is a real effect, not a restore.
    const write_body = arms[write_road orelse return false];
    var field_inst: ?Air.Inst.Index = null;
    var store_inst: ?Air.Inst.Index = null;
    var wscan = write_body.cursor();
    while (wscan.next()) |member| {
        switch (tags[@intFromEnum(member)]) {
            .struct_field_ptr_index_0 => field_inst = member,
            .store, .store_safe => store_inst = member,
            else => {},
        }
    }
    const field = field_inst orelse return false;
    const store = store_inst orelse return false;
    const dest = datas[@intFromEnum(store)].bin_op.lhs.toIndexAllowNone() orelse return false;
    if (dest != field) return false;
    const src = datas[@intFromEnum(store)].bin_op.rhs.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(src)] != .save_err_return_trace_index) return false;
    return true;
}

/// Interior test for a routed trace-restore block (see traceRestoreOf): true when the
/// user sits in the container body or either arm (the container itself is covered by
/// the plain membership test at each call site). Lets the segment-dominance gate treat
/// an interior read as sitting in the container's segment (the container rides that
/// segment verbatim, in order).
fn traceRestoreHolds(sema: *const Sema, block: Air.Inst.Index, user: Air.Inst.Index) bool {
    if (!traceRestoreOf(sema, block)) return false;
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, datas[@intFromEnum(block)].ty_pl.payload);
    const container_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
    var scan = container_body.cursor();
    while (scan.next()) |member| if (member == user) return true;
    const cond = container_body.at(0);
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_body = borrowBody(
        sema, cond_extra.end + cond_extra.data.then_body_len, cond_extra.data.else_body_len,
    );
    const arms = [_]BodyRef{ then_body, else_body };
    for (arms) |arm| {
        var arm_scan = arm.cursor();
        while (arm_scan.next()) |member| if (member == user) return true;
    }
    return false;
}

/// Decode one station marker into a survey site (the callee/arity/frame rules the
/// top-level scan enforces; null = out of scope). Shared by the top-level scan and the
/// catch-join admission so both admit exactly the same stations. The callee-body query
/// is the upstream read the scan already performs; miss paths append no AIR.
fn decodeStationSite(
    pt: Zcu.PerThread,
    sema_mut: *Sema,
    marker: Air.Inst.Index,
) Zcu.SemaError!?ZSite {
    const sema: *const Sema = sema_mut;
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(marker)] != .@"z_call") return null;
    const child_r_ty: Type = datas[@intFromEnum(marker)].ty_pl.ty.toType();
    const marker_payload = datas[@intFromEnum(marker)].ty_pl.payload;
    const inner_idx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[marker_payload + 1]);
    if (tags[@intFromEnum(inner_idx)] != .call) return null;
    const call_op = datas[@intFromEnum(inner_idx)].pl_op;
    const call_payload = call_op.payload;
    const extra_idx: usize = @intCast(sema.air_extra.items[call_payload]);
    if (extra_idx < z_hidden_param_count) return null;
    const call_arg_refs: []const Air.Inst.Ref =
        @ptrCast(sema.air_extra.items[call_payload + 1 ..][0..extra_idx]);
    const site_users: []const Air.Inst.Ref = call_arg_refs[0 .. extra_idx - z_hidden_param_count];
    const callee_ref = call_op.operand;
    const callee_value = (sema_mut.resolveValue(callee_ref) catch return null) orelse return null;
    const interned_index = callee_value.toIntern();
    if (ip.indexToKey(interned_index) != .func) return null;
    const callee_ty = Type.fromInterned(ip.indexToKey(interned_index).func.ty);
    const callee_info = zcu.typeToFunc(callee_ty) orelse return null;
    if (callee_info.comptime_bits != 0) return null;
    if (callee_info.param_types.len < z_hidden_param_count) return null;
    if (site_users.len != callee_info.param_types.len - z_hidden_param_count) return null;
    var site = ZSite{
        .marker = marker, .inner = inner_idx, .callee_ref = callee_ref, .callee_func_idx = interned_index,
        .args = .empty, .ptypes = .empty, .child_ty = undefined,
        .child_r_ty = child_r_ty,
    };
    errdefer {
        site.args.deinit(gpa);
        site.ptypes.deinit(gpa);
    }
    try site.args.appendSlice(gpa, site_users);
    try site.ptypes.appendSlice(gpa, callee_info.param_types.get(ip)[0..callee_info.param_types.len]);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_expand_active.contains(interned_index)) return null;
        zcu.z_expand_active.put(gpa, interned_index, {}) catch return null;
        zcu.comp.mutex.unlock();
        defer zcu.comp.mutex.lock();
        pt.ensureFuncBodyUpToDate(interned_index) catch return null;
        _ = zcu.z_expand_active.swapRemove(interned_index);
    }
    site.child_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const owner_nav = ip.indexToKey(interned_index).func.owner_nav;
        if (zcu.frame_ty_of.get(interned_index)) |owner_frame_ty|
            break :blk Type.fromInterned(owner_frame_ty);
        if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(owner_nav)))) |owner_frame_ty|
            break :blk Type.fromInterned(owner_frame_ty);
        return null;
    };
    return site;
}

/// Pre-station body members a catch-join hoists into the earlier segment (see
/// CatchJoin): side-effect-free data and var-slot stores evaluate exactly once there;
/// the emission rewrite drops their container copies. Debug/trace bookkeeping stays
/// put. Ordinary calls stay out: their error-trace saves would split across the hoist.
fn catchJoinHoists(tag: Air.Inst.Tag) bool {
    if (isDbgDecoration(tag)) return false;
    return compPureData(tag) or tag == .store or tag == .store_safe;
}

/// Recognize a catch-join container over a station (read-only; null = other shapes).
/// Shape: a non-void `block` whose body is dbg/err-trace bookkeeping plus exactly one
/// `z_call` station and one `is_non_err` over it, ending in `cond_br`; the success arm
/// unwraps the payload into a valued br, the fallback arm carries err-trace plumbing
/// and a constant fallback into a valued br. Arms stay station/control-flow/return/call
/// free, so the join is a pure value merge the segment flow can emit verbatim once the
/// station is a registered site. Interior defs other than the station must not escape
/// the container: the verbatim container emits them once, so an outside reader past a
/// suspend would miss its spill (the station itself is exempt, its use points ride the
/// marker-spill registration).
fn catchJoinStationOf(sema: *const Sema, block: Air.Inst.Index) Zcu.SemaError!?Air.Inst.Index {
    const gpa = sema.gpa;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(block)] != .block) return null;
    if (datas[@intFromEnum(block)].ty_pl.ty.toType().toIntern() == .void_type) return null;
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, datas[@intFromEnum(block)].ty_pl.payload);
    if (block_extra.data.body_len < 3) return null;
    const container_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
    const cond = container_body.at(container_body.len - 1);
    if (tags[@intFromEnum(cond)] != .cond_br) return null;
    var station: ?Air.Inst.Index = null;
    var err_check: ?Air.Inst.Index = null;
    var seen_station = false;
    // The terminator cond_br is validated above; scan the middle only.
    var scan = container_body.range(0, container_body.len - 1);
    while (scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (tag == .@"z_call") {
            if (station != null) return null;
            station = member;
            seen_station = true;
            continue;
        }
        if (tag == .is_non_err) {
            if (err_check != null) return null;
            err_check = member;
            continue;
        }
        if (isDbgDecoration(tag) or tag == .save_err_return_trace_index) continue;
        // Argument-computation prefix (Sema evaluates call args inside the block):
        // hoisted into the earlier segment at admission, so only pre-station.
        if (!seen_station and catchJoinHoists(tag)) continue;
        return null;
    }
    const station_inst = station orelse return null;
    const err_inst = err_check orelse return null;
    const cond_operand = datas[@intFromEnum(cond)].pl_op.operand.toIndexAllowNone() orelse return null;
    if (cond_operand != err_inst) return null;
    if (datas[@intFromEnum(err_inst)].un_op.toIndexAllowNone() != station_inst) return null;
    const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_body = borrowBody(
        sema, cond_extra.end + cond_extra.data.then_body_len, cond_extra.data.else_body_len,
    );
    if (then_body.len == 0 or else_body.len == 0) return null;
    // Success arm: the payload unwrap feeds a valued br back to the container.
    const then_tail = then_body.at(then_body.len - 1);
    if (tags[@intFromEnum(then_tail)] != .br) return null;
    if (datas[@intFromEnum(then_tail)].br.block_inst != block) return null;
    var payload_unwrap: ?Air.Inst.Index = null;
    var then_scan = then_body.range(0, then_body.len - 1);
    while (then_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (tag == .unwrap_errunion_payload) {
            if (payload_unwrap != null) return null;
            if (datas[@intFromEnum(member)].ty_op.operand.toIndexAllowNone() != station_inst) return null;
            payload_unwrap = member;
            continue;
        }
        return null;
    }
    const payload_inst = payload_unwrap orelse return null;
    if (datas[@intFromEnum(then_tail)].br.operand.toIndexAllowNone() != payload_inst) return null;
    // Fallback arm: err-trace plumbing plus a constant fallback into a valued br.
    const else_tail = else_body.at(else_body.len - 1);
    if (tags[@intFromEnum(else_tail)] != .br) return null;
    if (datas[@intFromEnum(else_tail)].br.block_inst != block) return null;
    const fallback_ref = datas[@intFromEnum(else_tail)].br.operand;
    if (fallback_ref == .none) return null;
    if (fallback_ref.toIndexAllowNone() != null) return null;
    var else_scan = else_body.range(0, else_body.len - 1);
    while (else_scan.next()) |member| {
        const tag = tags[@intFromEnum(member)];
        if (isDbgDecoration(tag)) continue;
        if (tag == .unwrap_errunion_err) {
            if (datas[@intFromEnum(member)].ty_op.operand.toIndexAllowNone() != station_inst) return null;
            continue;
        }
        if (tag == .save_err_return_trace_index or tag == .err_return_trace or
            tag == .struct_field_ptr_index_0 or tag == .struct_field_ptr_index_1 or
            tag == .store or tag == .store_safe or tag == .bitcast)
        {
            continue;
        }
        return null;
    }
    // Interior defs other than the station must not escape the container.
    var interior: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer interior.deinit(gpa);
    var body_scan = container_body.cursor();
    var pre_station = true;
    while (body_scan.next()) |member| {
        if (member == station_inst) {
            pre_station = false;
            continue;
        }
        // Hoisted prefix members are ordinary segment members now (the existing
        // gates cover their uses); only the kept middle stays escape-checked.
        if (pre_station and catchJoinHoists(tags[@intFromEnum(member)])) continue;
        try interior.put(gpa, member, {});
    }
    var then_all = then_body.cursor();
    while (then_all.next()) |member| try interior.put(gpa, member, {});
    var else_all = else_body.cursor();
    while (else_all.next()) |member| try interior.put(gpa, member, {});
    var escape_walker = FindWalker{ .sema = sema };
    const inst_count: u32 = @intCast(sema.air_instructions.len);
    var interior_it = interior.iterator();
    while (interior_it.next()) |entry| {
        const def = entry.key_ptr.*;
        var user_idx: u32 = 0;
        while (user_idx < inst_count) : (user_idx += 1) {
            const user: Air.Inst.Index = @enumFromInt(user_idx);
            if (user == def) continue;
            if (interior.contains(user)) continue;
            if (isAnyDbgDecoration(tags[@intFromEnum(user)])) continue;
            const outcome = try escape_walker.visit(user, .{ .find = def });
            if (!outcome.ok) return null;
            if (outcome.found) return null;
        }
    }
    return station_inst;
}

/// Drop the station from an admitted catch-join container body (see CatchJoin): every
/// use point was rewritten to a spill-slot load before emission, so the raw marker must
/// not reach codegen. Rebuilds the body payload (R3: the owned snapshot detaches before
/// the addExtra growth); a second call over an already rewritten body keeps it as-is.
fn rewriteCatchJoin(sema: *Sema, join: CatchJoin, gpa: std.mem.Allocator) Zcu.SemaError!void {
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, dataOf(sema, join.container).ty_pl.payload);
    const block_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
    var kept: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer kept.deinit(gpa);
    var scan = block_body.cursor();
    var dropped = false;
    var pre_station = true;
    while (scan.next()) |member| {
        if (member == join.station) {
            pre_station = false;
            dropped = true;
            continue;
        }
        // Drop the hoisted prefix copies with the station (see CatchJoin): they
        // already evaluate once in the earlier segment.
        if (pre_station and catchJoinHoists(tagOf(sema, member))) {
            dropped = true;
            continue;
        }
        try kept.append(gpa, member);
    }
    if (!dropped) return;
    const new_extra = try sema.addExtra(Air.Block{ .body_len = @intCast(kept.items.len) });
    try sema.air_extra.ensureUnusedCapacity(gpa, kept.items.len);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(kept.items));
    setPayload(sema, join.container, new_extra);
}

/// Converge a return-dispatch tail into a join block (see RetDispatch): both arm rets
/// become plain `br` joins under a synthetic void block, and the existing terminal
/// delivery stores the value (both roads carry the same complete error-union value, so
/// no per-arm store is needed). The block+cond+br shape is the proven catch-container
/// form: backend airCondBr builds no continuation block, so a diverging cond must close
/// its enclosing body (rewriting arm rets into DONE jumps instead strands the terminal
/// delivery behind a terminated cursor - Invalid instruction with no BB). Branch hints
/// are dropped (perf only). Returns the join block to emit in place of the cond.
fn rewriteRetDispatch(
    sema: *Sema,
    writer: *LowerWriter,
    dispatch: RetDispatch,
    gpa: std.mem.Allocator,
) Zcu.SemaError!Air.Inst.Index {
    const view = airViewOf(sema);
    const cond_extra = view.extraData(Air.CondBr, dataOf(sema, dispatch.cond).pl_op.payload);
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_body = borrowBody(
        sema, cond_extra.end + cond_extra.data.then_body_len, cond_extra.data.else_body_len,
    );
    const check = dataOf(sema, dispatch.cond).pl_op.operand;
    // Reserve the join index first: arm breaks target it, the cond carries the arms,
    // the block carries the cond.
    const join = try writer.appendBlock(&[_]Air.Inst.Index{}, .void_type);
    const arms = [_]BodyRef{ then_body, else_body };
    var new_items: [2]std.ArrayListUnmanaged(Air.Inst.Index) = .{ .empty, .empty };
    defer new_items[0].deinit(gpa);
    defer new_items[1].deinit(gpa);
    for (arms, 0..) |arm, arm_idx| {
        var scan = arm.cursor();
        while (scan.next()) |member| {
            // Arm rets are dropped: the terminal store delivers the value on both roads.
            if (tagOf(sema, member) == .ret or tagOf(sema, member) == .ret_safe) continue;
            try new_items[arm_idx].append(gpa, member);
        }
        try new_items[arm_idx].append(gpa, try writer.appendBr(join, .void_value));
    }
    const cond = try writer.appendCondBr(check, new_items[0].items, new_items[1].items);
    var join_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer join_body.deinit(gpa);
    try join_body.append(gpa, cond);
    const join_extra = try sema.addExtra(Air.Block{ .body_len = 1 });
    try sema.air_extra.ensureUnusedCapacity(gpa, 1);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(join_body.items));
    setPayload(sema, join, join_extra);
    return join;
}

/// Purity rules shared by a flow container's own body (terminator excluded) and its arm
/// bodies: pure data / dbg / store / call only, every branch targeting the container itself,
/// no nested container / marker / return. Members are appended to `subtree` for the escape
/// checks that follow.
fn pureFlowBodyOk(
    sema: *const Sema,
    block: Air.Inst.Index,
    body: []const Air.Inst.Index,
    subtree: *std.ArrayListUnmanaged(Air.Inst.Index),
    gpa: std.mem.Allocator,
) Zcu.SemaError!bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    for (body) |member| {
        const tag = tags[@intFromEnum(member)];
        switch (tag) {
            .br => if (datas[@intFromEnum(member)].br.block_inst != block) return false,
            .unreach => {},
            .cond_br,
            .block,
            .loop,
            .switch_br,
            .loop_switch_br,
            .ret,
            .ret_safe,
            .@"z_call",
            .z_yield,
            .z_spawn,
            .z_resume,
            .z_cancel,
            .z_task,
            => return false,
            else => if (!compPureData(tag) and !isDbgDecoration(tag) and
                tag != .dbg_var_ptr and tag != .dbg_var_val and tag != .dbg_arg_inline and
                tag != .store and tag != .store_safe and tag != .call and
                tag != .call_never_tail and tag != .call_always_tail and
                tag != .call_never_inline) return false,
        }
        try subtree.append(gpa, member);
    }
    return true;
}

/// Pure flow container recognition (top-level blocks the main scan routes verbatim into the
/// flow): a block whose body is pure data / dbg / store / call code plus the trailing
/// conditional, every br targeting the block itself, no nested container / marker / return /
/// branch-out. Such a block rides the flow as one member with its internal control flow
/// intact - how if-expressions and if-statements outside the station machinery reach
/// codegen. Two escape rules keep the verbatim copy sound: inner values may not be used
/// outside the container (the copy defines them on one road only), and a container routed
/// past the pre zone may not read a value defined in the first-entry zone or an earlier
/// segment (the same road problem in the read direction). .arg / constants / inner values
/// stay always readable.
fn pureFlowContainerOk(
    sema: *const Sema,
    survey: *const PlantSurvey,
    block: Air.Inst.Index,
) Zcu.SemaError!bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, datas[@intFromEnum(block)].ty_pl.payload);
    const container_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
    if (container_body.len == 0) return false;
    const terminator = container_body.at(container_body.len - 1);
    const term_tag = tags[@intFromEnum(terminator)];
    // A conditional joins two arms, a switch one per case plus the else; both branch back to
    // the container carrying their values, so both ride the flow the same way. Other
    // terminators (return / marker / nested container) are not flow containers.
    if (term_tag != .cond_br and term_tag != .switch_br) return false;
    const gpa = sema.gpa;
    var arm_bodies: std.ArrayListUnmanaged([]const Air.Inst.Index) = .empty;
    defer arm_bodies.deinit(gpa);
    if (term_tag == .cond_br) {
        const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(terminator)].pl_op.payload);
        try arm_bodies.append(gpa, borrowBody(
            sema,
            cond_extra.end,
            cond_extra.data.then_body_len,
        ).get());
        try arm_bodies.append(gpa, borrowBody(
            sema,
            cond_extra.end + cond_extra.data.then_body_len,
            cond_extra.data.else_body_len,
        ).get());
    } else {
        var case_iter = view.unwrapSwitch(terminator).iterateCases();
        while (case_iter.next()) |switch_case| try arm_bodies.append(gpa, switch_case.body);
        try arm_bodies.append(gpa, case_iter.elseBody());
    }
    var subtree: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer subtree.deinit(gpa);
    if (!try pureFlowBodyOk(
        sema,
        block,
        container_body.get()[0 .. @as(usize, container_body.len) - 1],
        &subtree,
        gpa,
    )) return false;
    for (arm_bodies.items) |arm_body| {
        if (!try pureFlowBodyOk(sema, block, arm_body, &subtree, gpa)) return false;
    }
    // The terminator reads inner values (the condition, the switch operand) like any other
    // member, so it joins the subtree instead of counting as an outside user.
    try subtree.append(gpa, terminator);
    var walker = FindWalker{ .sema = sema };
    const inst_count: u32 = @intCast(sema.air_instructions.len);
    for (subtree.items) |inner| {
        for (0..inst_count) |cursor| {
            const user: Air.Inst.Index = @enumFromInt(cursor);
            if (user == block) continue;
            var in_subtree = false;
            for (subtree.items) |member| if (member == user) {
                in_subtree = true;
                break;
            };
            if (in_subtree) continue;
            const outcome = try walker.visit(user, .{ .find = inner });
            if (!outcome.ok) return false;
            if (outcome.found) return false;
        }
    }
    if (survey.sites.items.len == 0) return true; // Pre zone: same-zone reads stay valid.
    for (survey.pre_code.items) |cross_member| {
        for (subtree.items) |inner| {
            const outcome = try walker.visit(inner, .{ .find = cross_member });
            if (!outcome.ok) return false;
            if (outcome.found) return false;
        }
    }
    for (survey.segments.items[0 .. survey.segments.items.len - 1]) |segment| {
        for (segment.items) |cross_member| {
            for (subtree.items) |inner| {
                const outcome = try walker.visit(inner, .{ .find = cross_member });
                if (!outcome.ok) return false;
                if (outcome.found) return false;
            }
        }
    }
    return true;
}

// ==== Part 11: PlantCtx session carrier + emitSegFlow ====
/// Emit the segment flow: append each member as-is; on an early-exit container
/// placeholder (early_rets hit) -> expand: chain-head z_task derivation (bitcast(task_arg);
/// the task_arg entry parameter dominates everything) + predicate chain as-is (in-chain
/// z_task references already remapped) + cond payload rebuilt as then=[result_store?(C) +
/// z_br(DONE)] else=[z_br(CONT)] + z_label(CONT) continuing the line (native cond_br
/// arms each form their own LLVM BB; multi-container chained CONT). Container skeletons
/// (block/br/ret as-is) go orphan-unreachable with zero residue. Values travel
/// result_ptr (store inside the then arm, dominance always holds), static jumps, zero
/// select - computed-goto isomorphic. The block-body and cond-extra borrows are used right after
/// reading; all addExtra/append come after (reallocation-safe).
/// Terminal-shape shared state for comp assembly (switch/loop): lowerCompPlant builds
/// it once before the terminal branch; shape functions unwrap what they need. Kills the
/// 35/23-arg positional signatures (long same-type Ref runs were silent swap bugs in
/// waiting) in favor of two-arg calls. Base interned refs travel as ctx.refs (derived
/// once via BaseRefs.derive); stage splits later read/write this object.
const PlantCtx = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    writer: *LowerWriter,
    func_index: InternPool.Index,
    result_ty: Type,
    task_ty: Type,
    user_count: u32,
    z_main: *std.ArrayListUnmanaged(Air.Inst.Index),
    owned_main_body: []const Air.Inst.Index,
    pre_code: []const Air.Inst.Index,
    task_arg_idx: Air.Inst.Index,
    result_arg: ?Air.Inst.Index,
    frame_arg: Air.Inst.Index,
    z_ret: Air.Inst.Index,
    casted_idx: Air.Inst.Index,
    pc_ptr_idx: Air.Inst.Index,
    base_idx: Air.Inst.Index,
    frame_ptr_ref: Air.Inst.Ref,
    refs: BaseRefs,
    result_ptr: ?Air.Inst.Ref,
    child_slot: u32,
    max_child_ty: Type,
    spill_base: u32,
    // Resume-road crossing slot base (loop only; appended after spill slots and the
    // cond-station res slot so no existing numbering shifts; dangling (unused) when the
    // loop has no crossings).
    cross_base: u32,
    dispatch_ids: *std.ArrayListUnmanaged(u32),
    frame_ty: Type,
    // Assembly session carrier: everything plantPrepare, plantFrontAssemble and the
    // tail need beyond (pt, ctx) travels here. Borrow-only contract: lowerCompPlant
    // owns the pointed-to storage (z_main/writer/dispatch_ids/z_cont_id/prefix) with
    // plant-side defer deinit; ctx never owns. survey stays mutable: switch/loop
    // lowering takes mutable site pointers and setup-spill rewrites site args
    // through survey.
    survey: *PlantSurvey,
    frame_aref: Air.Inst.Ref,
    z_station_count: u32,
    z_exit_id: u32,
    z_done_id: u32,
    z_cont_id: *u32,
    z_yield_ret: Air.Inst.Index,
    prefix: *std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)),
    // Slot-layout carriers (derived in plantPrepare, used by the arm trunk in
    // plantFrontAssemble; pure functions of child_slot, carried like the ids above).
    carrier_frame: u32,
    carrier_task: u32,
    carrier_result: u32,
    // Numbering ids derived in plantPrepare, consumed by plantFrontAssemble.
    z_join_id: u32,
    z_resume_select_id: u32,
    z_sink_id: u32,
    // Flat-line predicate snapshot (computed by plantFrontAssemble, read by the flat
    // fast-path gate after it returns; the snapshot keeps the value fixed across the
    // switch/loop lowering calls in between).
    is_flat_line: bool,
};

/// Segment-flow membership: whether `inst` is emitted as part of `segment`'s flow. True for a
/// top-level member, and for a member of a recognized early-return container's predicate
/// chain: emitSegFlow splices that chain into the segment at the container's position, so
/// chained instructions are emitted (and remapped together with marker spill values) right
/// there. Membership decides marker availability: in-segment uses take the else-head child
/// value directly, anything else needs the frame slot. The marker-use gate and the emission
/// must agree, so both call this. Value spills (non-marker) keep the plain top-level test:
/// their use points are registered by the gate from top-level members only, so a chain-internal
/// value use stays unregistered and fails loud on the final assert instead of being remapped
/// to a slot this segment never stores.
fn segFlowHolds(
    sema: *const Sema,
    survey: *const PlantSurvey,
    segment: []const Air.Inst.Index,
    inst: Air.Inst.Index,
) bool {
    for (segment) |member| {
        if (member == inst) return true;
        // Nested early-return container: the body is emitted at the container's own emission
        // point, so its members are reachable exactly where the container is. "Later segment"
        // membership is therefore the container's, and dominance still holds: a body operand
        // referring to an earlier value gets the same frame-load remap the container does.
        for (survey.nested_exits.items) |nested_exit| {
            if (nested_exit.container != member) continue;
            const data = dataOf(sema, member).pl_op.payload;
            const body_len: u32 = sema.air_extra.items[data];
            var body_scan = borrowBody(sema, data + 1, body_len).cursor();
            while (body_scan.next()) |body_member| if (body_member == inst) return true;
        }
        // Catch-join container: the body and both arms emit at the container's own
        // position, so interior station uses share the container's segment membership
        // (the marker gate and the emission agree on availability).
        for (survey.catch_joins.items) |join| {
            if (join.container != member) continue;
            const join_extra = airViewOf(sema).extraData(Air.Block, dataOf(sema, member).ty_pl.payload);
            const join_body = borrowBody(sema, join_extra.end, join_extra.data.body_len);
            var join_scan = join_body.cursor();
            while (join_scan.next()) |join_member| if (join_member == inst) return true;
            if (join_extra.data.body_len == 0) continue;
            const join_cond = join_body.at(join_extra.data.body_len - 1);
            if (tagOf(sema, join_cond) != .cond_br) continue;
            const join_cond_extra =
                airViewOf(sema).extraData(Air.CondBr, dataOf(sema, join_cond).pl_op.payload);
            var join_then =
                borrowBody(sema, join_cond_extra.end, join_cond_extra.data.then_body_len).cursor();
            while (join_then.next()) |arm_member| if (arm_member == inst) return true;
            var join_else = borrowBody(
                sema,
                join_cond_extra.end + join_cond_extra.data.then_body_len,
                join_cond_extra.data.else_body_len,
            ).cursor();
            while (join_else.next()) |arm_member| if (arm_member == inst) return true;
        }
        var is_early_ret = false;
        for (survey.early_rets.items) |early_ret| {
            if (early_ret.block == member) {
                is_early_ret = true;
                break;
            }
        }
        if (!is_early_ret) continue;
        const block_extra = airViewOf(sema).extraData(Air.Block, dataOf(sema, member).ty_pl.payload);
        var chain = bodyRefOf(
            sema,
            bodyOf(sema.air_extra.items, block_extra.end, block_extra.data.body_len),
        ).range(0, block_extra.data.body_len - 1);
        while (chain.next()) |chain_member| if (chain_member == inst) return true;
    }
    return false;
}

/// Is `inst` a member of a recognized early-return container's predicate chain? Chain
/// members are reachable only at their expansion point, and the expansion re-derives chain
/// z_task references (remapping them to its own head copy), so segment-level use rules do
/// not apply to them.
fn inEarlyRetChain(sema: *const Sema, survey: *const PlantSurvey, inst: Air.Inst.Index) bool {
    const datas = sema.air_instructions.items(.data);
    for (survey.early_rets.items) |early_ret| {
        const block_extra = airViewOf(sema).extraData(Air.Block, datas[@intFromEnum(early_ret.block)].ty_pl.payload);
        const block_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
        var chain_scan = block_body.range(0, block_body.len - 1);
        while (chain_scan.next()) |member| if (member == inst) return true;
    }
    return false;
}

/// Deliver a recognized nested early return (see nestedExitOf): rebuild the container body
/// with every ret replaced by a store of its operand into the result slot plus a static jump
/// to DONE, then hand the container back for verbatim emission. No new label and no join: the
/// diverging road leaves through the dispatch table (a z_br is a computed jump, valid from
/// inside a nested body - the same mechanism earlyRetOf's expansion uses inside its arms),
/// while the other road falls through as before. Rebuilding needs offset handles: the appends
/// below grow the instruction table, so a bound body slice would dangle (see BodyRef).
fn rewriteNestedExit(
    sema: *Sema,
    writer: *LowerWriter,
    container: Air.Inst.Index,
    result_ptr: ?Air.Inst.Ref,
    done_id: u32,
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    const data = dataOf(sema, container).pl_op.payload;
    const body_len: u32 = sema.air_extra.items[data];
    const body = borrowBody(sema, data + 1, body_len);
    var items: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer items.deinit(gpa);
    var scan = body.cursor();
    while (scan.next()) |member| {
        const tag = tagOf(sema, member);
        if (tag != .ret and tag != .ret_safe) {
            try items.append(gpa, member);
            continue;
        }
        const operand = dataOf(sema, member).un_op;
        if (operand != .void_value) {
            const slot = result_ptr orelse gateFail("non-void nested early-ret requires the result pointer"); // The prologue / admission predicate guarantees it
            try items.append(gpa, try writer.appendStore(slot, operand));
        }
        try items.append(gpa, try writer.appendZBr(done_id));
    }
    const new_extra = try sema.addExtra(Air.Try{ .body_len = @intCast(items.items.len) });
    try sema.air_extra.ensureUnusedCapacity(gpa, items.items.len);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(items.items));
    setPayload(sema, container, new_extra);
}

/// Segment-flow expansion: splices a pure instruction list into the emission
/// stream, expanding early-return predicate chains at their expansion points.
/// Everything but the list arrives via ctx (unwrapped at the header); the list
/// varies per call (pre-code, per-station segments).
fn emitSegFlow(
    pt: Zcu.PerThread,
    sema: *Sema,
    ctx: *PlantCtx,
    inst_list: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const gpa = pt.zcu.gpa;
    const writer = ctx.writer;
    const z_main = ctx.z_main;
    const early_rets = ctx.survey.early_rets.items;
    const nested_exits = ctx.survey.nested_exits.items;
    const result_ty = ctx.result_ty;
    const result_ptr_ref = ctx.result_ptr;
    const done_id = ctx.z_done_id;
    const task_ref = ctx.task_arg_idx.toRef();
    const cont_id_ptr = ctx.z_cont_id;
    for (inst_list) |inst| {
        // Return-dispatch tail: converge both arm rets into a join block (see
        // RetDispatch); the terminal delivery stores the value on both roads.
        if (ctx.survey.ret_dispatch) |dispatch| {
            if (dispatch.cond == inst) {
                try z_main.append(gpa, try rewriteRetDispatch(sema, writer, dispatch, gpa));
                continue;
            }
        }
        // Catch-join container: drop the admitted station from the rebuilt body, then
        // emit verbatim (see CatchJoin).
        for (ctx.survey.catch_joins.items) |join| {
            if (join.container != inst) continue;
            try rewriteCatchJoin(sema, join, gpa);
            break;
        }
        // Nested early-return container: rewrite the delivery road, then emit verbatim.
        var found_exit: ?*const NestedExit = null;
        for (nested_exits) |*nested_exit| {
            if (nested_exit.container == inst) {
                found_exit = nested_exit;
                break;
            }
        }
        if (found_exit != null) {
            try rewriteNestedExit(sema, writer, inst, result_ptr_ref, done_id, gpa);
            try z_main.append(gpa, inst);
            continue;
        }
        var found_ret: ?*const ZEarlyRet = null;
        for (early_rets) |*early_ret| {
            if (early_ret.block == inst) {
                found_ret = early_ret;
                break;
            }
        }
        const early_ret = found_ret orelse {
            try z_main.append(gpa, inst);
            continue;
        };
        const cont_id = cont_id_ptr.*;
        cont_id_ptr.* += 1;
        const view = airViewOf(sema);
        const block_extra = view.extraData(Air.Block, dataOf(sema, early_ret.block).ty_pl.payload);
        // Offset handles (see BodyRef): the loop below appends instructions, reallocating the
        // instruction table, so a bound .items(.data) slice would dangle there - instruction
        // reads stay live (dataOf) and bodies read through handles/cursors (R1/R2).
        const block_body = bodyRefOf(
            sema,
            bodyOf(sema.air_extra.items, block_extra.end, block_extra.data.body_len),
        );
        const cond = block_body.at(block_body.len - 1);
        const ret_cond_extra = view.extraData(Air.CondBr, dataOf(sema, cond).pl_op.payload);
        const then_body = bodyRefOf(
            sema,
            bodyOf(sema.air_extra.items, ret_cond_extra.end, ret_cond_extra.data.then_body_len),
        );
        // Derive chain-head z_tasks (per def; remap in-chain references - chain members
        // are reachable only at expansion points, mutating data is safe).
        for (early_ret.tasks.items) |task_def| {
            const task_ty = dataOf(sema, task_def).ty_op.ty;
            const task_bitcast = try writer.appendBitcast(task_ty, task_ref);
            try z_main.append(gpa, task_bitcast);
            var walker = RefWalker{ .sema = sema };
            var pred_scan = block_body.range(0, block_body.len - 1);
            while (pred_scan.next()) |member| {
                const outcome = try walker.visit(member, .{
                    .replace = .{ .old = task_def, .new = task_bitcast.toRef() },
                });
                if (!outcome.ok) gateFail("task predicate-chain remap re-run failed");
                // (allowlist); deterministic re-runs must be ok
            }
            // Take replace together for then real code too (landing in the same R-road then
            // arm after expansion; ret becomes result_store, nothing else changes).
            var task_scan = then_body.cursor();
            while (task_scan.next()) |member| {
                const tag = tagOf(sema, member);
                if (isDbgDecoration(tag) or tag == .ret or tag == .ret_safe) continue;
                const outcome = try walker.visit(member, .{
                    .replace = .{ .old = task_def, .new = task_bitcast.toRef() },
                });
                if (!outcome.ok) gateFail("task then-arm remap re-run failed");
                // (allowlist); deterministic re-runs must be ok
            }
        }
        // Predicate chain (with dbg) lands in the segment flow as-is.
        try z_main.appendSlice(gpa, block_body.get()[0 .. block_body.len - 1]);
        // Rebuild the cond payload (hints kept as-is; both arms terminate with static-jump
        // z_br). Fresh view + live fetch: instructions grew in the loop above.
        const cond_extra = airViewOf(sema).extraData(Air.CondBr, dataOf(sema, cond).pl_op.payload);
        var then_list: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer then_list.deinit(gpa);
        var else_list: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer else_list.deinit(gpa);
        // then real code (errdefer inline bodies) lands in the then arm as-is (gate section
        // verified: allowlist + no-escape; the skeleton goes orphan so the original body
        // never emits, effects happen once; ret becomes result_store + z_br (below), dbg kept).
        var then_scan = then_body.cursor();
        while (then_scan.next()) |member| {
            const tag = tagOf(sema, member);
            if (tag == .ret or tag == .ret_safe) continue;
            try then_list.append(gpa, member);
        }
        if (result_ty.toIntern() != .void_type and early_ret.ret_payload != .void_value) {
            const result_ptr_val = result_ptr_ref orelse gateFail("non-void early-ret requires the result pointer"); // The non-void gate
            // guarantees the prologue already synthesized
            const store = try writer.appendStore(result_ptr_val, early_ret.ret_payload);
            try then_list.append(gpa, store);
        }
        try then_list.append(gpa, try writer.appendZBr(done_id));
        try else_list.append(gpa, try writer.appendZBr(cont_id));
        const hints = cond_extra.data.branch_hints;
        const new_cond_extra = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(then_list.items.len),
            .else_body_len = @intCast(else_list.items.len),
            .branch_hints = hints,
        });
        try sema.air_extra.ensureUnusedCapacity(gpa, then_list.items.len + else_list.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_list.items));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_list.items));
        setPayload(sema, cond, new_cond_extra);
        try z_main.append(gpa, cond);
        try z_main.append(gpa, try writer.appendZLabel(cont_id));
    }
}

// ==== Part 12: comp lowering (lowerCompLoop/Switch/LoopBodyFast) ====
/// Assemble the loop: the loop skeleton stays in place, the suspend arm splices a
/// re-drive. Arm-shape layout (main body top-level sequence, original order):
/// [passthrough] prologue (upstream already landed in z_main:
/// casted/base/param/result/dispatch/label0/pre) wrap container as-is (block/loop/repeat/
/// cond all untouched) suspend arm = [arm-head original code, setup (child pc=0 + args),
/// Resume 1 label + re-derive + call + cmp + store pc + z_condbr(cmp->EXIT,CONT), CONT label +
/// arm-tail original code (i+=1 + br back to the body block to recompute cond)] tail ret
/// rerouted to DONE + twin tails (isomorphic with leaf). Invariants: resume 1 lands inside the
/// arm (first entry must pass the arm-head setup, child frame persistent; re-entry
/// dispatches straight to resume 1 past setup); CONT lands inside the arm (done continues with
/// a body-tail back-jump, no dispatch); the loop condition recomputes every round
/// (natural semantics). Body-shape layout (whiletrue; the loop body laid flat is the
/// suspend body, leading early-exit block untouched): suspend body = [leading block
/// as-is, setup, resume 1...z_condbr(cmp->EXIT,CONT), CONT label + tail code as-is, repeat].
/// Invariants: break-out-of-wrap lands on the post-wrap main road (a jump to DONE
/// immediately follows the wrap, guaranteed by the main structure); bare while(true) with
/// no leading block (EXIT-idle "yield forever") already rejected by the locator, nothing
/// to handle.
fn lowerCompLoop(
    ctx: *const PlantCtx,
    loop_site: *ZLoopSite,
)  Zcu.SemaError!bool {
    const pt = ctx.pt;
    const sema = ctx.sema;
    const writer = ctx.writer;
    const func_index = ctx.func_index;
    const result_ty = ctx.result_ty;
    const task_ty = ctx.task_ty;
    const user_count = ctx.user_count;
    const z_main = ctx.z_main;
    const owned_main_body = ctx.owned_main_body;
    const pre_code = ctx.pre_code;
    const task_arg_idx = ctx.task_arg_idx;
    const result_arg = ctx.result_arg;
    const frame_arg = ctx.frame_arg;
    const z_ret = ctx.z_ret;
    const casted_idx = ctx.casted_idx;
    const pc_ptr_idx = ctx.pc_ptr_idx;
    const base_idx = ctx.base_idx;
    const frame_ptr_ref = ctx.frame_ptr_ref;
    const u32_ptr_ref = ctx.refs.u32_ptr_ref;
    const u32_ref = ctx.refs.u32_ref;
    const usize_ref = ctx.refs.usize_ref;
    const zero_u32 = ctx.refs.zero_u32;
    const yielded_ref = ctx.refs.yielded_ref;
    const done_ref = ctx.refs.done_ref;
    const anyopaque_ptr_ref = ctx.refs.anyopaque_ptr_ref;
    const opt_anyopaque_ref = ctx.refs.opt_anyopaque_ref;
    const null_opt = ctx.refs.null_opt;
    const result_ptr = ctx.result_ptr;
    const child_slot = ctx.child_slot;
    const max_child_ty = ctx.max_child_ty;
    const spill_base = ctx.spill_base;
    const cross_base = ctx.cross_base;
    const dispatch_ids = ctx.dispatch_ids;
    const frame_ty = ctx.frame_ty;

    // First-increment pillar gate (other shapes explicitly rejected, zero mutation; the
    // gate section already guarantees void children + arm discipline + arg dominance).
    // Body shape vs arm shape: different write-back targets (loop payload laid flat vs
    // cond arm); assembly forks downstream, material synthesis shared.
    if (!loop_site.then_arm) return false; // else-arm suspends are another round
    // Second increment: non-void R tail convergence (multi-var load-shape reload /
    // constant direct-store; other shapes explicitly rejected). Load-reload soundness:
    // tail linearity (load->dbg->ret, no interleaved stores) + type match; values travel
    // result_ptr. Generalization: tail load ptrs split in two - inst ptr (var frame slot
    // slot pointer, remapped at rewrite time) -> the framed slot it reads (the gate resolves the
    // raw alloc or its entry-derived slot pointer; non-tail allocs ride along untouched); interned ptr
    // (global constant address, no inst dependency) -> DONE arm recomputes load with the
    // same ptr (executes once after the loop, always dominates). Other shapes (inst ptr
    // outside alloc_defs) -> explicitly rejected.
    var tail_const: ?Air.Inst.Ref = null;
    var tail_slot_load = false;
    var tail_slot: u32 = 0;
    var tail_global_load = false;
    var tail_global_ptr: Air.Inst.Ref = undefined;
    if (result_ty.toIntern() != .void_type) {
        _ = result_ptr orelse return false;
        const ret_operand = dataOf(sema, z_ret).un_op;
        if (ret_operand.toIndexAllowNone()) |operand_idx| {
            if (tagOf(sema, operand_idx) != .load) return false;
            const load_ty = dataOf(sema, operand_idx).ty_op.ty.toType();
            if (load_ty.toIntern() != result_ty.toIntern()) return false;
            const load_operand = dataOf(sema, operand_idx).ty_op.operand;
            if (load_operand.toIndexAllowNone()) |load_operand_idx| {
                // Tail-slot resolution, dual world: plantPrepare rewrote every alloc user
                // to its entry-derived slot pointer before dispatch, so the tail load
                // normally references a field pointer (struct_field_ptr into the frame); the raw
                // arm covers pre-rewrite order. Single-alloc shapes resolve slot 0.
                const tail_view = airViewOf(sema);
                const slot: ?u32 = blk: {
                    for (loop_site.alloc_defs.items, 0..) |alloc_def, alloc_idx| {
                        if (alloc_def == load_operand_idx) break :blk @intCast(alloc_idx);
                    }
                    if (tagOf(sema, load_operand_idx) == .struct_field_ptr) {
                        const field_payload = dataOf(sema, load_operand_idx).ty_pl.payload;
                        const field_extra = tail_view.extraData(Air.StructField, field_payload);
                        const struct_ptr = field_extra.data.struct_operand.toIndexAllowNone() orelse break :blk null;
                        if (struct_ptr != casted_idx) break :blk null;
                        const field = field_extra.data.field_index;
                        const field_base: u32 = 1 + user_count;
                        const alloc_count: u32 = @intCast(loop_site.alloc_defs.items.len);
                        if (field < field_base or field >= field_base + alloc_count) break :blk null;
                        break :blk field - field_base;
                    }
                    break :blk null;
                };
                tail_slot = slot orelse return false;
                tail_slot_load = true;
            } else {
                tail_global_load = true;
                tail_global_ptr = load_operand;
            }
        } else tail_const = ret_operand;
    }
    if (loop_site.marker_pos >= loop_site.arm_owned.items.len) return false; // Position accounting (consistent
    // with the gate snapshot, belt and suspenders)
    // Crossing wiring check (prepare snapshots one type per registered def; a mismatch
    // means the survey/prepare contract drifted).
    if (loop_site.cross_defs.items.len != loop_site.cross_tys.items.len) return false;
    _ = task_ty;
    _ = owned_main_body;
    _ = pre_code;
    _ = result_arg;
    _ = frame_arg;
    _ = pc_ptr_idx;
    _ = frame_ptr_ref;
    _ = anyopaque_ptr_ref;
    const gpa = sema.gpa;
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    // Slice hygiene: never cache tags/datas/extra across appends; fetch live
    // uniformly below (items() returns the newest head each time). Numbering (the gate
    // guarantees sites/arms... loop station count N = 1 or 2 (cond-bit consumption takes
    // two stations); resume id = 1..N (cond station = 1, body station = 2), EXIT/DONE = N+1/N+2,
    // CONT_b/CONT_c = N+3/N+4; static jumps never enter the dispatch table (pc never takes
    // them), dispatch_ids only need uniqueness).
    const has_cond = loop_site.cond_site;
    const z_station_count: u32 = if (has_cond) 2 else 1;
    const z_resume_cond_id: u32 = 1;
    const z_resume_label_id: u32 = if (has_cond) 2 else 1;
    const z_exit_id: u32 = z_station_count + 1;
    const z_done_id: u32 = z_station_count + 2;
    const z_cont_id: u32 = z_station_count + 3; // Body-station CONT (done continues arm-tail code)
    const z_cont_cond_id: u32 = z_station_count + 4; // cond-station CONT (done continues bool decision)
    try dispatch_ids.appendSlice(gpa, &.{ z_cont_id, z_cont_cond_id });
    // New suspend arm = [arm-head original code, setup, resume 1...CONT, arm-tail original code]
    // (marker + inner filtered by identity + alloc skipped; owned snapshot reused, no
    // re-locating drift; positional values + owned copies, append-reallocation safe).
    var then_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer then_arm.deinit(gpa);
    for (loop_site.arm_owned.items[0..loop_site.marker_pos]) |member| {
        if (member == loop_site.marker or member == loop_site.inner) continue;
        if (tagOf(sema, member) == .alloc) continue;
        try then_arm.append(gpa, member);
    }
    // Resume-road crossing stores (head defs used past the marker; slots live at the
    // frame-construction tail). Stored at head end on the first-entry road; the resume
    // road skips the head and reloads from the frame in the R1 zone below.
    for (loop_site.cross_defs.items, 0..) |cross_def, cross_idx| {
        const cross_ty = loop_site.cross_tys.items[cross_idx];
        const spill_slot_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(cross_ty)).toIntern()),
            casted_idx.toRef(),
            @intCast(cross_base + @as(u32, @intCast(cross_idx))),
        );
        const slot_store = try writer.appendStore(spill_slot_ptr.toRef(), cross_def.toRef());
        try then_arm.appendSlice(gpa, &.{ spill_slot_ptr, slot_store });
    }
    // setup (child pc=0 + args stored into the child frame; first entry executes in
    // order, re-entry dispatches past; re-running every round = a fresh child call).
    const setup_child_ptr = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        casted_idx.toRef(),
        child_slot,
    );
    const setup_child_typed = try writer.appendBitcast(
        Air.internedToRef((try pt.singleMutPtrType(loop_site.child_ty)).toIntern()),
        setup_child_ptr.toRef(),
    );
    const setup_child_pc_ptr = try writer.appendFieldPtr(u32_ptr_ref, setup_child_typed.toRef(), z_frame_field_pc);
    const setup_child_pc_store = try writer.appendStore(setup_child_pc_ptr.toRef(), zero_u32);
    try then_arm.appendSlice(gpa, &.{ setup_child_ptr, setup_child_typed, setup_child_pc_ptr, setup_child_pc_store });
    for (loop_site.args.items, 0..) |arg_ref, arg_idx| {
        const arg_ty = Type.fromInterned(loop_site.ptypes.items[arg_idx]);
        const param_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(arg_ty)).toIntern()),
            setup_child_typed.toRef(),
            @intCast(1 + arg_idx),
        );
        const store = try writer.appendStore(param_ptr.toRef(), arg_ref);
        try then_arm.appendSlice(gpa, &.{ param_ptr, store });
    }
    // Resume 1 (re-entry section; setup values don't dominate on re-entry - child slots + args
    // all freshly derived / directly referenced). Args used directly (the gate guarantees
    // prologue dominance: .arg already synced to frame loads / constants; flat arg-back
    // is always a no-op here, so skipped).
    try then_arm.append(gpa, try writer.appendZLabel(z_resume_label_id));
    const resume_child_ptr = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        casted_idx.toRef(),
        child_slot,
    );
    const resume_child_typed = try writer.appendBitcast(
        Air.internedToRef((try pt.singleMutPtrType(loop_site.child_ty)).toIntern()),
        resume_child_ptr.toRef(),
    );
    try then_arm.appendSlice(gpa, &.{ resume_child_ptr, resume_child_typed });
    // Resume-road crossing reloads (one SSA def per spilled head value, dominating the
    // call and the arm tail on both roads; setup above keeps the head originals).
    var reload_refs: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
    defer reload_refs.deinit(gpa);
    for (loop_site.cross_tys.items, 0..) |cross_ty, cross_idx| {
        const spill_slot_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(cross_ty)).toIntern()),
            casted_idx.toRef(),
            @intCast(cross_base + @as(u32, @intCast(cross_idx))),
        );
        const reload = try writer.appendLoad(Air.internedToRef(cross_ty.toIntern()), spill_slot_ptr.toRef());
        try then_arm.appendSlice(gpa, &.{ spill_slot_ptr, reload });
        try reload_refs.append(gpa, reload.toRef());
    }
    const child_any = try writer.appendBitcast(
        Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
        resume_child_typed.toRef(),
    );
    try then_arm.append(gpa, child_any);
    // Call-site args take the reloads for crossing defs (the resume road never runs
    // setup; setup above keeps the head originals which dominate it).
    var call_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
    defer call_args.deinit(gpa);
    try call_args.appendSlice(gpa, loop_site.args.items);
    for (call_args.items) |*call_arg| {
        if (call_arg.toIndexAllowNone()) |arg_idx| {
            for (loop_site.cross_defs.items, 0..) |cross_def, cross_idx| {
                if (arg_idx == cross_def) {
                    call_arg.* = reload_refs.items[cross_idx];
                    break;
                }
            }
        }
    }
    // Rewrite post-marker uses of crossing defs to the reloads (arm tail verbatim plus
    // one level of nested members, mirroring the survey use surface; setup keeps the
    // originals, so this stays targeted and never flat-scans).
    var walker = RefWalker{ .sema = sema };
    for (loop_site.cross_defs.items, 0..) |cross_def, cross_idx| {
        const reload = reload_refs.items[cross_idx];
        for (loop_site.arm_owned.items[loop_site.marker_pos + 1 ..]) |tail_inst| {
            if (tail_inst == loop_site.marker or tail_inst == loop_site.inner) continue;
            if (tagOf(sema, tail_inst) == .block) {
                const block_payload = dataOf(sema, tail_inst).ty_pl.payload;
                const view = airViewOf(sema);
                const block_extra = view.extraData(Air.Block, block_payload);
                const block_body = borrowBody(
                    sema,
                    block_extra.end,
                    block_extra.data.body_len,
                );
                var member_scan = block_body.cursor();
                while (member_scan.next()) |member| {
                    if (tagOf(sema, member) == .cond_br) {
                        const cond_extra = view.extraData(
                            Air.CondBr,
                            dataOf(sema, member).pl_op.payload,
                        );
                        const then_body = borrowBody(
                            sema,
                            cond_extra.end,
                            cond_extra.data.then_body_len,
                        );
                        const else_body = borrowBody(
                            sema,
                            cond_extra.end + cond_extra.data.then_body_len,
                            cond_extra.data.else_body_len,
                        );
                        for ([2]BodyRef{ then_body, else_body }) |arm_body| {
                            var arm_scan = arm_body.cursor();
                            while (arm_scan.next()) |arm_inst| {
                                const arm_outcome = try walker.visit(arm_inst, .{
                                    .replace = .{ .old = cross_def, .new = reload },
                                });
                                if (!arm_outcome.ok) return false;
                            }
                        }
                    }
                    const member_outcome = try walker.visit(member, .{
                        .replace = .{ .old = cross_def, .new = reload },
                    });
                    if (!member_outcome.ok) return false;
                }
                continue;
            }
            const tail_outcome = try walker.visit(tail_inst, .{
                .replace = .{ .old = cross_def, .new = reload },
            });
            if (!tail_outcome.ok) return false;
        }
        // Loop-body post-code uses (for-desugar increment class: the resume road skips the
        // pre-code that produced the operand, so it takes the reload too).
        for (loop_site.post_body.items) |post_inst| {
            const post_outcome = try walker.visit(post_inst, .{
                .replace = .{ .old = cross_def, .new = reload },
            });
            if (!post_outcome.ok) return false;
        }
    }
    const call = try compChildCall(
        pt, sema, writer, loop_site.callee_ref, call_args.items,
        task_arg_idx.toRef(), child_any.toRef(), null_opt,
    );
    try then_arm.append(gpa, call);
    const cmp = try writer.appendCmpEq(call.toRef(), yielded_ref);
    try then_arm.append(gpa, cmp);
    // Suspend stores pc (main-frame casted field0 freshly derived inside the arm;
    // child-frame pc banned: writing it pins the main pc at 0).
    const pc_field_ptr = try writer.appendFieldPtr(u32_ptr_ref, casted_idx.toRef(), z_frame_field_pc);
    const resume_addr = try writer.appendZLabelAddr(z_resume_label_id, usize_ref);
    const pc_offset = try writer.appendSub(resume_addr.toRef(), base_idx.toRef());
    const pc_offset32 = try writer.appendTrunc(u32_ref, pc_offset.toRef());
    const pc_store = try writer.appendStore(pc_field_ptr.toRef(), pc_offset32.toRef());
    // yielded staticized (yielded -> EXIT suspend-return, else -> CONT lands in arm; the
    // select + dual-address-take + indirectbr four-piece set retired; airZCondBr's first
    // enabled test).
    const suspend_jump = try writer.appendZCondBr(cmp.toRef(), z_exit_id, z_cont_id);
    try then_arm.appendSlice(gpa, &.{ pc_field_ptr, resume_addr, pc_offset, pc_offset32, pc_store, suspend_jump });
    // CONT label + arm-tail original code (i+=1 + br back to the body block to recompute
    // cond; same identity filtering).
    try then_arm.append(gpa, try writer.appendZLabel(z_cont_id));
    for (loop_site.arm_owned.items[loop_site.marker_pos + 1 ..]) |member| {
        if (member == loop_site.marker or member == loop_site.inner) continue;
        if (tagOf(sema, member) == .alloc) continue;
        try then_arm.append(gpa, member);
    }
    // cond-bit consumption: rebuild the cond block payload (block body = [pre-station original
    // code, cond station assembly, cond_br]). Cond station assembly (isomorphic with body
    // stations): setup (child slot pc=0 + args; every round wraps back falling in from
    // the block head = a fresh child) -> R_cond label (re-entry goes straight) ->
    // re-derive + res slot (spill_base fixed position, frame already holds the slot) ->
    // call -> cmp -> store pc (R_cond offset) -> z_condbr(cmp->EXIT,CONT_c); CONT_c label ->
    // bool load (res slot) -> cond_br operand rewritten = load ref (the original marker
    // orphaned). cond_br arms rebuilt with independent extras (next section: then = bump
    // station assembly new_then, else as-is).
    if (loop_site.cond_site) {
        const fresh_view = airViewOf(sema);
        const cond_block_extra = fresh_view.extraData(
            Air.Block,
            dataOf(sema, loop_site.loop_body).ty_pl.payload,
        );
        const orig_cond_body = borrowBody(sema, cond_block_extra.end, cond_block_extra.data.body_len);
        var new_cond_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer new_cond_body.deinit(gpa);
        // Pre-station original code (dbg etc.; the locator gate guarantees only dbg before
        // the marker, carried over as-is).
        try new_cond_body.appendSlice(gpa, orig_cond_body.get()[0..loop_site.cond_marker_pos]);
        // setup: child pc=0 + args stored into the child frame (isomorphic with body
        // stations; same-type gate guarantees child_ty = loop_site.child_ty).
        const cond_child_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            casted_idx.toRef(),
            child_slot,
        );
        const cond_child_typed = try writer.appendBitcast(
            Air.internedToRef((try pt.singleMutPtrType(loop_site.cond_child_ty)).toIntern()),
            cond_child_ptr.toRef(),
        );
        const cond_child_pc_ptr = try writer.appendFieldPtr(u32_ptr_ref, cond_child_typed.toRef(), z_frame_field_pc);
        const cond_child_pc_store = try writer.appendStore(cond_child_pc_ptr.toRef(), zero_u32);
        try new_cond_body.appendSlice(gpa, &.{ cond_child_ptr, cond_child_typed, cond_child_pc_ptr, cond_child_pc_store });
        for (loop_site.cond_args.items, 0..) |cond_arg_ref, cond_arg_pos| {
            const cond_arg_ty = Type.fromInterned(loop_site.cond_ptypes.items[cond_arg_pos]);
            const cond_param_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(cond_arg_ty)).toIntern()),
                cond_child_typed.toRef(),
                @intCast(1 + cond_arg_pos),
            );
            const cond_store = try writer.appendStore(cond_param_ptr.toRef(), cond_arg_ref);
            try new_cond_body.appendSlice(gpa, &.{ cond_param_ptr, cond_store });
        }
        // R_cond (re-entry label; resume pc = R_cond offset goes straight, past setup).
        try new_cond_body.append(gpa, try writer.appendZLabel(z_resume_cond_id));
        // Re-derive + res slot (child results written to the main-frame spill_base slot;
        // passed in via opt ptr at call time).
        const cond_resume_child_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            casted_idx.toRef(),
            child_slot,
        );
        const cond_resume_child_typed = try writer.appendBitcast(
            Air.internedToRef((try pt.singleMutPtrType(loop_site.cond_child_ty)).toIntern()),
            cond_resume_child_ptr.toRef(),
        );
        const cond_child_any = try writer.appendBitcast(
            Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
            cond_resume_child_typed.toRef(),
        );
        const cond_result_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(loop_site.cond_child_r_ty)).toIntern()),
            casted_idx.toRef(),
            spill_base,
        );
        const cond_result_any = try writer.appendBitcast(
            Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
            cond_result_ptr.toRef(),
        );
        const cond_result_opt = try writer.appendWrapOptional(opt_anyopaque_ref, cond_result_any.toRef());
        try new_cond_body.appendSlice(gpa, &.{ cond_resume_child_ptr, cond_resume_child_typed, cond_child_any, cond_result_ptr, cond_result_any, cond_result_opt });
        const cond_call = try compChildCall(
            pt, sema, writer, loop_site.cond_callee_ref, loop_site.cond_args.items,
            task_arg_idx.toRef(), cond_child_any.toRef(), cond_result_opt.toRef(),
        );
        const cond_cmp = try writer.appendCmpEq(cond_call.toRef(), yielded_ref);
        try new_cond_body.appendSlice(gpa, &.{ cond_call, cond_cmp });
        // Suspend stores pc (R_cond offset; main-frame root, done-road residue read by
        // nobody).
        const cond_pc_field = try writer.appendFieldPtr(u32_ptr_ref, casted_idx.toRef(), z_frame_field_pc);
        const cond_resume_addr = try writer.appendZLabelAddr(z_resume_cond_id, usize_ref);
        const cond_pc_offset = try writer.appendSub(cond_resume_addr.toRef(), base_idx.toRef());
        const cond_pc_offset32 = try writer.appendTrunc(u32_ref, cond_pc_offset.toRef());
        const cond_pc_store = try writer.appendStore(cond_pc_field.toRef(), cond_pc_offset32.toRef());
        const cond_suspend_jump = try writer.appendZCondBr(cond_cmp.toRef(), z_exit_id, z_cont_cond_id);
        try new_cond_body.appendSlice(gpa, &.{ cond_pc_field, cond_resume_addr, cond_pc_offset, cond_pc_offset32, cond_pc_store, cond_suspend_jump });
        // CONT_c label + bool load (res slot; the cond value feeds the cond_br condition
        // bit).
        try new_cond_body.append(gpa, try writer.appendZLabel(z_cont_cond_id));
        const cond_result_load = try writer.appendLoad(Air.internedToRef(loop_site.cond_child_r_ty.toIntern()), cond_result_ptr.toRef());
        try new_cond_body.append(gpa, cond_result_load);
        // Post-marker remainder (the gate admits only dbg) + cond_br in place. Range cursor:
        // dozens of extra-growing appends ran since the borrow above (this exact drift - a
        // second use 70 lines later - is why iteration goes through the handle).
        var post_scan = orig_cond_body.range(loop_site.cond_marker_pos + 1, orig_cond_body.len - 1);
        while (post_scan.next()) |member| try new_cond_body.append(gpa, member);
        try new_cond_body.append(gpa, loop_site.cond);
        // Write back the cond block payload (Block payload; members include
        // assembly-fresh insts + the original cond_br).
        const new_block_extra = try sema.addExtra(Air.Block{ .body_len = @intCast(new_cond_body.items.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_cond_body.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_cond_body.items));
        setPayload(sema, loop_site.loop_body, new_block_extra);
        // cond_br operand rewritten = bool load ref (the original marker orphaned,
        // unreachable).
        dataPtrOf(sema, loop_site.cond).pl_op.operand = cond_result_load.toRef();
    }
    // Rebuild the cond payload (arm shape; fresh then + old else as-is + hints snapshot
    // kept; old then orphaned). Slice hygiene: copy the keep side owned first (addExtra
    // reallocation dangles); extraData uses a live-fetched Air.
    if (!loop_site.body_line) {
        const fresh_air = airViewOf(sema);
        const cond_extra = fresh_air.extraData(
            Air.CondBr,
            dataOf(sema, loop_site.cond).pl_op.payload,
        );
        const orig_then = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
        const orig_else = borrowBody(
            sema,
            cond_extra.end + cond_extra.data.then_body_len,
            cond_extra.data.else_body_len,
        );
        const keep_other: BodyRef = if (loop_site.then_arm) orig_else else orig_then;
        var keep_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer keep_owned.deinit(gpa);
        try keep_owned.appendSlice(gpa, keep_other.get());
        const hints = loop_site.arm_hints;
        const new_cond_extra = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(if (loop_site.then_arm) then_arm.items.len else keep_owned.items.len),
            .else_body_len = @intCast(if (loop_site.then_arm) keep_owned.items.len else then_arm.items.len),
            .branch_hints = hints,
        });
        try sema.air_extra.ensureUnusedCapacity(gpa, then_arm.items.len + keep_owned.items.len);
        if (loop_site.then_arm) {
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm.items));
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(keep_owned.items));
        } else {
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(keep_owned.items));
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm.items));
        }
        setPayload(sema, loop_site.cond, new_cond_extra);
    } else {
        // Rebuild the loop payload (body shape; leading block as-is + fresh body + repeat;
        // the loop instruction payload points back, skeleton member indices unchanged).
        // Slice hygiene: land the fresh body in an ArrayList first (extra
        // reallocation-safe during appends), then write back the whole payload.
        const fresh_loop = airViewOf(sema);
        const loop_extra = fresh_loop.extraData(
            Air.Block,
            dataOf(sema, loop_site.loop_body).ty_pl.payload,
        );
        const orig_loop_body = borrowBody(sema, loop_extra.end, loop_extra.data.body_len);
        var new_loop_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer new_loop_body.deinit(gpa);
        try new_loop_body.appendSlice(gpa, orig_loop_body.get()[0..loop_site.marker_pos]);
        try new_loop_body.appendSlice(gpa, then_arm.items);
        try new_loop_body.appendSlice(gpa, orig_loop_body.get()[loop_site.marker_pos + 1 ..]);
        const new_block_extra = try sema.addExtra(Air.Block{ .body_len = @intCast(new_loop_body.items.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_loop_body.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_loop_body.items));
        setPayload(sema, loop_site.loop_body, new_block_extra);
    }
    // Main road: append the wrap container as-is (skeleton untouched; loop/body-block
    // payload member indices unchanged, zero touching).
    try z_main.append(gpa, loop_site.wrap);
    // Tail (loop exit -> jump DONE + twin tails; isomorphic with leaf twin tails). The
    // loop tail statically jumps straight to DONE (labeladdr+indirectbr retired).
    const tail_jump = try writer.appendZBr(z_done_id);
    const done_label = try writer.appendZLabel(z_done_id);
    try z_main.appendSlice(gpa, &.{ tail_jump, done_label });
    // DONE arm: void returns done directly; non-void stores result_ptr then returns done
    // (isomorphic with flat non-void).
    if (result_ty.toIntern() == .void_type) {
        const done_ret = try writer.appendRet(done_ref);
        try z_main.append(gpa, done_ret);
    } else {
        const result_ptr_val = result_ptr.?;
        var ret_value: Air.Inst.Ref = undefined;
        if (tail_slot_load) {
            // Var slot reload (entry-derivation isomorphic: var_base = 1+user_count + slot;
            // dominance always holds).
            const var_base: u32 = 1 + user_count;
            const slot_ty = loop_site.alloc_tys.items[tail_slot];
            const field_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(slot_ty)).toIntern()),
                casted_idx.toRef(),
                @intCast(var_base + tail_slot),
            );
            const field_load = try writer.appendLoad(Air.internedToRef(slot_ty.toIntern()), field_ptr.toRef());
            try z_main.appendSlice(gpa, &.{ field_ptr, field_load });
            ret_value = field_load.toRef();
        } else if (tail_global_load) {
            // Recompute the global constant address (interned ptr has no inst dependency;
            // executes once after the loop, always dominates).
            const global_load = try writer.appendLoad(Air.internedToRef(result_ty.toIntern()), tail_global_ptr);
            try z_main.append(gpa, global_load);
            ret_value = global_load.toRef();
        } else ret_value = tail_const.?;
        const store = try writer.appendStore(result_ptr_val, ret_value);
        const done_ret = try writer.appendRet(done_ref);
        try z_main.appendSlice(gpa, &.{ store, done_ret });
    }
    const exit_label = try writer.appendZLabel(z_exit_id);
    const yield_ret = try writer.appendRet(yielded_ref);
    try z_main.appendSlice(gpa, &.{ exit_label, yield_ret });
    try writer.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const owner_nav = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(owner_nav)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-loop", .{func_index});
    return true;
}

/// Assemble the comp switch container: skeleton in place (wrap block + switch_br routing
/// kept), arm bodies spliced into station-assembly sections. Shape: each arm = [pre-arm
/// code (dbg), single z_call (station), arm-tail code (br out of the container)]. Layout:
/// prologue (upstream already landed in z_main: casted/base/dispatch/label0) wrap
/// container as-is (block body = switch_br payload rebuilt: arm bodies -> station
/// sections) post-block tail code as-is (loads etc.; ret remapped = [store?] + z_br DONE)
/// DONE/EXIT twin tails. Arm station section = [pre-arm code, setup (child pc=0 + args),
/// R_arm label (re-entry goes straight), re-derive + res slot (non-void children)
/// ...call...cmp...store pc (R_arm offset)...z_condbr(cmp->EXIT,CONT_arm), CONT_arm label,
/// arm-tail code (br out of container)]. Routing runs at runtime (native switch_br);
/// resume pc lands in the actually-executed arm. Invariants: R_arm lands inside the arm
/// (first entry must pass the arm-head setup; re-entry dispatches straight past);
/// CONT_arm lands inside the arm (done continues with arm-tail out-of-block); EXIT/DONE
/// sit at the z_main tail.
fn lowerCompSwitch(
    ctx: *const PlantCtx,
    switch_site: *ZSwitchSite,
)  Zcu.SemaError!bool {
    const pt = ctx.pt;
    const sema = ctx.sema;
    const writer = ctx.writer;
    const func_index = ctx.func_index;
    const result_ty = ctx.result_ty;
    const z_main = ctx.z_main;
    const z_ret = ctx.z_ret;
    const casted_idx = ctx.casted_idx;
    const base_idx = ctx.base_idx;
    const u32_ptr_ref = ctx.refs.u32_ptr_ref;
    const u32_ref = ctx.refs.u32_ref;
    const usize_ref = ctx.refs.usize_ref;
    const zero_u32 = ctx.refs.zero_u32;
    const yielded_ref = ctx.refs.yielded_ref;
    const done_ref = ctx.refs.done_ref;
    const null_opt = ctx.refs.null_opt;
    const result_ptr = ctx.result_ptr;
    const task_arg_idx = ctx.task_arg_idx;
    const child_slot = ctx.child_slot;
    const max_child_ty = ctx.max_child_ty;
    const frame_ty = ctx.frame_ty;

    const gpa = sema.gpa;
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    // Numbering: N = arm count; R_arm = arm order + 1 (1..N); EXIT/DONE = N+1/N+2;
    // CONT_arm = N+3+i (static jumps).
    const z_station_count: u32 = @intCast(switch_site.arm_count);
    const z_exit_id: u32 = z_station_count + 1;
    const z_done_id: u32 = z_station_count + 2;
    // Generate per-arm station sections (splice: pre-arm code + setup + R label +
    // re-derive + call + cmp + store pc + jump + CONT label + arm-tail code.
    // marker/inner filtered by identity; alloc absent (locator gate).
    var new_arms: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty;
    defer {
        for (new_arms.items) |*new_arm| new_arm.deinit(gpa);
        new_arms.deinit(gpa);
    }
    for (switch_site.arms.items, 0..) |*arm_site, arm_idx| {
        var arm_buf: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        errdefer arm_buf.deinit(gpa);
        const resume_id: u32 = @intCast(arm_idx + 1);
        const z_cont_id: u32 = z_station_count + 3 + @as(u32, @intCast(arm_idx));
        // Pre-arm code (dbg etc.).
        for (arm_site.arm_owned.items[0..arm_site.marker_pos]) |member| {
            if (member == arm_site.marker or member == arm_site.inner) continue;
            try arm_buf.append(gpa, member);
        }
        // setup (child pc=0 + args stored into the child frame; first entry executes in
        // order, re-entry dispatches past the R label).
        const setup_child_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            casted_idx.toRef(),
            child_slot,
        );
        const setup_child_typed = try writer.appendBitcast(
            Air.internedToRef((try pt.singleMutPtrType(arm_site.child_ty)).toIntern()),
            setup_child_ptr.toRef(),
        );
        const setup_child_pc_ptr = try writer.appendFieldPtr(u32_ptr_ref, setup_child_typed.toRef(), z_frame_field_pc);
        const setup_child_pc_store = try writer.appendStore(setup_child_pc_ptr.toRef(), zero_u32);
        try arm_buf.appendSlice(gpa, &.{ setup_child_ptr, setup_child_typed, setup_child_pc_ptr, setup_child_pc_store });
        for (arm_site.args.items, 0..) |arg_ref, arg_idx| {
            const arg_ty = Type.fromInterned(arm_site.ptypes.items[arg_idx]);
            const param_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(arg_ty)).toIntern()),
                setup_child_typed.toRef(),
                @intCast(1 + arg_idx),
            );
            const store = try writer.appendStore(param_ptr.toRef(), arg_ref);
            try arm_buf.appendSlice(gpa, &.{ param_ptr, store });
        }
        // R label (re-entry point; resume pc = R offset goes straight, past setup).
        try arm_buf.append(gpa, try writer.appendZLabel(resume_id));
        // Re-derive (child slot fresh; void children have no res slot).
        const resume_child_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            casted_idx.toRef(),
            child_slot,
        );
        const resume_child_typed = try writer.appendBitcast(
            Air.internedToRef((try pt.singleMutPtrType(arm_site.child_ty)).toIntern()),
            resume_child_ptr.toRef(),
        );
        const child_any = try writer.appendBitcast(
            Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
            resume_child_typed.toRef(),
        );
        try arm_buf.appendSlice(gpa, &.{ resume_child_ptr, resume_child_typed, child_any });
        const call = try compChildCall(
            pt, sema, writer, arm_site.callee_ref, arm_site.args.items,
            task_arg_idx.toRef(), child_any.toRef(), null_opt,
        );
        const cmp = try writer.appendCmpEq(call.toRef(), yielded_ref);
        try arm_buf.appendSlice(gpa, &.{ call, cmp });
        // Suspend stores pc (R_arm offset; main-frame root, done-road residue read by
        // nobody).
        const pc_field_ptr = try writer.appendFieldPtr(u32_ptr_ref, casted_idx.toRef(), z_frame_field_pc);
        const resume_addr = try writer.appendZLabelAddr(resume_id, usize_ref);
        const pc_offset = try writer.appendSub(resume_addr.toRef(), base_idx.toRef());
        const pc_offset32 = try writer.appendTrunc(u32_ref, pc_offset.toRef());
        const pc_store = try writer.appendStore(pc_field_ptr.toRef(), pc_offset32.toRef());
        const suspend_jump = try writer.appendZCondBr(cmp.toRef(), z_exit_id, z_cont_id);
        try arm_buf.appendSlice(gpa, &.{ pc_field_ptr, resume_addr, pc_offset, pc_offset32, pc_store, suspend_jump });
        // CONT label + arm-tail code (br out of container; as-is). The arm-tail br's
        // operand rewritten: was = marker void value (marker filtered, never emitted ->
        // dangling, zassert proves it) -> .void_value equivalent.
        try arm_buf.append(gpa, try writer.appendZLabel(z_cont_id));
        for (arm_site.arm_owned.items[arm_site.marker_pos + 1 ..]) |member| {
            if (member == arm_site.marker or member == arm_site.inner) continue;
            const tag = tagOf(sema, member);
            if (tag == .br) {
                dataPtrOf(sema, member).br.operand = .void_value;
            }
            try arm_buf.append(gpa, member);
        }
        try new_arms.append(gpa, arm_buf);
    }
    // Rebuild the switch payload for all arms (arm bodies -> station sections; skeleton
    // in place).
    if (!(try switchRewriteAll(sema, switch_site.switch_inst, new_arms.items))) return false;
    // Main road: append the wrap container (skeleton untouched).
    try z_main.append(gpa, switch_site.wrap);
    // Post-block tail code as-is (linear past the container; done is the only path out of
    // the block) + ret remap: ret -> [store result_ptr? (op value chained directly -
    // tail-zone defs emit before it)] + z_br DONE.
    const main_body_view = bodyRefOf(sema, airViewOf(sema).getMainBody());
    var past_wrap = false;
    var view_scan = main_body_view.cursor();
    while (view_scan.next()) |body_member| {
        if (!past_wrap) {
            if (body_member == switch_site.wrap) past_wrap = true;
            continue;
        }
        if (body_member == z_ret) continue; // ret replaced in place (below)
        try z_main.append(gpa, body_member);
    }
    // Non-void R: result_store chained directly (the z_ret op value already emitted in the
    // tail zone / constant).
    if (result_ty.toIntern() != .void_type) {
        const result_ref = result_ptr orelse return false;
        const ret_operand = dataOf(sema, z_ret).un_op;
        const store = try writer.appendStore(result_ref, ret_operand);
        try z_main.append(gpa, store);
    }
    const tail_jump = try writer.appendZBr(z_done_id);
    const done_label = try writer.appendZLabel(z_done_id);
    const done_ret = try writer.appendRet(done_ref);
    const exit_label = try writer.appendZLabel(z_exit_id);
    const yield_ret = try writer.appendRet(yielded_ref);
    try z_main.appendSlice(gpa, &.{ tail_jump, done_label, done_ret, exit_label, yield_ret });
    try writer.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const owner_nav = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(owner_nav)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-switch", .{func_index});
    return true;
}

/// Body-shape fast path (whiletrue; the gate section short-circuits straight here; main
/// road untouched, independent implementation). Shape: top level = passthrough + single
/// wrap + tail ret; loop body = [leading early-exit block, single z_call, tail code,
/// repeat]; vars (top-level allocs) framed, fully self-contained prologue
/// (casted/field_ptr/base/dispatch/label0) + top-level init store replay (once on first entry
/// after label0) + wrap container splice (new loop payload = [leading block, dbg, setup,
/// Resume 1 label, re-derive, call, cmp, cond_br{then:[store pc + jump EXIT], else:[tail code,
/// repeat]}] - resume 1 sits after setup, resume goes straight past the leading block/setup) +
/// tail DONE/EXIT twin tails. Frame layout = {pc, params.., var slot, child, carriersx3}.
/// Key laws: (1) values used inside the loop like field_ptr must be defined in the entry zone
// (before dispatch) - definitions after dispatch don't dominate resume 1 which resume jumps
/// to directly (same level as indirectbr targets); (2) native cond_br arms each form
/// their own LLVM BB, so tail code/repeat landing in the else arm has no no-BB problem
/// (flat z_condbr would break); (3) init stores banned from entry (resume re-runs would
/// zero them) and from the loop payload (every round would zero them); only once on
/// first entry after label0.
fn lowerCompLoopBodyFast(
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
    result_ty: Type,
    user_count: u32,
    loop_site: *ZLoopSite,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(func_index);
    var writer = LowerWriter{ .sema = sema };
    // Requirements (the gate section already guarantees most; defensive re-check here,
    // still rollbackable before rewriting): body shape / single var / void child
    // (non-void are other shapes) / args dominate the prologue / tail-code discipline.
    if (!loop_site.body_line) return false;
    if (loop_site.alloc_defs.items.len != 1) return false;
    if (loop_site.child_r_ty.toIntern() != .void_type) return false;
    if (result_ty.toIntern() != .void_type) return false;
    const main_body = bodyRefOf(sema, airViewOf(sema).getMainBody());
    var found_z_ret: ?Air.Inst.Index = null;
    var found_task_arg: ?Air.Inst.Index = null;
    var seen: u32 = 0;
    var arg_scan = main_body.cursor();
    while (arg_scan.next()) |body_member| {
        const tag = tagOf(sema, body_member);
        if (tag == .arg) {
            seen += 1;
            if (seen == user_count + 1) found_task_arg = body_member;
        }
        if (tag == .ret or tag == .ret_safe) {
            if (found_z_ret != null) return false;
            found_z_ret = body_member;
        }
    }
    if (found_z_ret == null) return false;
    const task_arg_idx = found_task_arg orelse return false;
    for (loop_site.args.items) |setup_arg| {
        const setup_arg_idx = setup_arg.toIndexAllowNone() orelse continue;
        if (tagOf(sema, setup_arg_idx) == .arg) continue;
        return false;
    }
    // Decode the marker (isomorphic with gate-section sites; split inner into native
    // call / callee / hidden).
    const marker_payload = dataOf(sema, loop_site.marker).ty_pl.payload;
    const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[marker_payload + 1]);
    if (tagOf(sema, inner) != .call) return false;
    const call_op = dataOf(sema, inner).pl_op;
    const call_payload = call_op.payload;
    const extra_idx: usize = @intCast(sema.air_extra.items[call_payload]);
    if (extra_idx < z_hidden_param_count) return false;
    const call_arg_refs: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[call_payload + 1 ..][0..extra_idx]);
    const site_users: []const Air.Inst.Ref = call_arg_refs[0 .. extra_idx - z_hidden_param_count];
    if (site_users.len != loop_site.args.items.len) return false;
    for (0..site_users.len) |user_idx| {
        if (@intFromEnum(site_users[user_idx]) != @intFromEnum(loop_site.args.items[user_idx])) return false;
    }
    const callee_ref = call_op.operand;
    const callee_value = (sema.resolveValue(callee_ref) catch return false) orelse return false;
    const interned_index = callee_value.toIntern();
    if (ip.indexToKey(interned_index) != .func) return false;
    const callee_ty = Type.fromInterned(ip.indexToKey(interned_index).func.ty);
    const callee_info = zcu.typeToFunc(callee_ty) orelse return false;
    if (callee_info.comptime_bits != 0) return false;
    if (callee_info.param_types.len < z_hidden_param_count) return false;
    if (site_users.len != callee_info.param_types.len - z_hidden_param_count) return false;
    const callee_ptypes: []const InternPool.Index = callee_info.param_types.get(ip)[0..callee_info.param_types.len];
    if (callee_ptypes.len != loop_site.ptypes.items.len) return false;
    for (callee_ptypes, 0..) |callee_ptype, ptype_idx| {
        if (callee_ptype != loop_site.ptypes.items[ptype_idx]) return false;
    }
    loop_site.callee_ref = callee_ref;
    loop_site.callee_func_idx = interned_index;
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_expand_active.contains(interned_index)) return false;
        zcu.z_expand_active.put(gpa, interned_index, {}) catch return false;
        zcu.comp.mutex.unlock();
        defer zcu.comp.mutex.lock();
        pt.ensureFuncBodyUpToDate(interned_index) catch return false;
        _ = zcu.z_expand_active.swapRemove(interned_index);
    }
    loop_site.child_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const owner_nav = ip.indexToKey(interned_index).func.owner_nav;
        if (zcu.frame_ty_of.get(interned_index)) |owner_frame_ty| break :blk Type.fromInterned(owner_frame_ty);
        if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(owner_nav)))) |owner_frame_ty|
            break :blk Type.fromInterned(owner_frame_ty);
        return false;
    };
    const max_child_ty = loop_site.child_ty;
    // Gate-check the true Task type (three-level lookup; miss -> false, still rollbackable
    // before rewriting). task referenced directly via task_arg_idx (linearly dominated inside
    // the arm).
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const has_task = zcu.z_fn_task_types.get(func_index) != null or
            zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(func.owner_nav))) != null;
        if (!has_task and func.generic_owner != .none) {
            const generic_owner_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(generic_owner_nav))) == null) return false;
        } else if (!has_task) return false;
    }
    const actor_ty = actorRetTyOf(zcu) orelse return false;
    const base_refs = try BaseRefs.derive(pt, actor_ty);
    const u32_ref = base_refs.u32_ref;
    const usize_ref = base_refs.usize_ref;
    const zero_u32 = base_refs.zero_u32;
    const u32_ptr_ref = base_refs.u32_ptr_ref;
    const yielded_ref = base_refs.yielded_ref;
    const done_ref = base_refs.done_ref;
    const anyopaque_ptr_ty = base_refs.anyopaque_ptr_ty;
    const opt_anyopaque_ty = base_refs.opt_anyopaque_ty;
    const null_opt = base_refs.null_opt;
    // carriers always registered as three slots in frame_ty (bitcasts synthesized on
    // site, no need to pre-store refs).

    // Frame type {pc:u32, params.., var slot, child, carriersx3} (fixed for the body
    // shape; spill always empty).
    var frame = FrameLayout{};
    defer frame.deinit(gpa);
    const frame_ty: Type = blk: {
        try frame.appendPc(gpa);
        var param_idx: u32 = 0;
        var param_scan = main_body.cursor();
        while (param_scan.next()) |inst| {
            if (tagOf(sema, inst) != .arg) continue;
            param_idx += 1;
            if (param_idx > user_count) break;
            try frame.appendParam(gpa, dataOf(sema, inst).arg.ty.toType().toIntern());
        }
        for (loop_site.alloc_tys.items) |alloc_ty| _ = try frame.appendVar(gpa, alloc_ty.toIntern());
        _ = try frame.appendChild(gpa, max_child_ty.toIntern());
        try frame.appendCarriers(
            gpa,
            anyopaque_ptr_ty.toIntern(),
            anyopaque_ptr_ty.toIntern(),
            opt_anyopaque_ty.toIntern(),
        );
        break :blk try frame.tupleType(gpa, pt);
    };
    const frame_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(frame_ty)).toIntern());
    const var_base: u32 = frame.varBase();
    const child_slot: u32 = frame.childSlot();
    // Numbering (loop takes 1; resume 1 = 1, EXIT/DONE = 2/3).
    const z_station_count: u32 = 1;
    const z_resume_label_id: u32 = 1;
    const z_exit_id: u32 = z_station_count + 1;
    const z_done_id: u32 = z_station_count + 2;
    var dispatch_ids: std.ArrayListUnmanaged(u32) = .empty;
    defer dispatch_ids.deinit(gpa);
    {
        for (0..z_station_count + 3) |i| try dispatch_ids.append(gpa, @intCast(i));
    }
    var z_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_main.deinit(gpa);
    var frame_arg: Air.Inst.Index = undefined;
    {
        var arg_count: u32 = 0;
        var frame_scan = main_body.cursor();
        while (frame_scan.next()) |inst| {
            if (tagOf(sema, inst) != .arg) continue;
            arg_count += 1;
            if (arg_count == user_count + 2) frame_arg = inst;
        }
    }
    const frame_aref = frame_arg.toRef();
    var emit_scan = main_body.cursor();
    while (emit_scan.next()) |inst| {
        switch (tagOf(sema, inst)) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index =>
                try z_main.append(gpa, inst),
            // dbg attachments follow the rewrite: var-ptr operands are old allocs, the
            // walker swaps them to slot pointers after rewriting; drop here first (old
            // alloc references must not enter the reachable body, otherwise zassert kills
            // them as dangling by mistake).
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {},
            else => {},
        }
    }
    // Collect top-level var init replay (body-shape leading materialization; the
    // body_pre_ok gate already guarantees the top level holds only alloc / store
    // (var-alloc sourced) / dbg-var (alloc sourced) / wrap / ret besides passthrough):
    // drop old alloc bodies (no runtime semantics after framing); stores (k=0 class) must
    // replay once on first entry after label0 - banned from entry (every driven resume
    // re-run would zero them) and from the loop payload (every round would zero them).
    // The walker already swapped all operands/dests to field_ptr (defined at entry, dominating
    // the label0 first-entry path).
    var init_replay: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer init_replay.deinit(gpa);
    var replay_scan = main_body.cursor();
    while (replay_scan.next()) |inst| {
        const inst_tag = tagOf(sema, inst);
        if (inst_tag == .store or inst_tag == .store_safe) {
            const store_op = dataOf(sema, inst).bin_op;
            const dest_idx = store_op.lhs.toIndex() orelse return false;
            var is_valloc = false;
            for (loop_site.alloc_defs.items) |alloc_def| if (alloc_def == dest_idx) {
                is_valloc = true;
                break;
            };
            if (!is_valloc) return false;
            try init_replay.append(gpa, inst);
            continue;
        }
        if (inst_tag == .dbg_var_ptr or inst_tag == .dbg_var_val) {
            const dbg_operand = dataOf(sema, inst).pl_op.operand;
            const operand_idx = dbg_operand.toIndexAllowNone() orelse return false;
            var is_valloc = false;
            for (loop_site.alloc_defs.items) |alloc_def| if (alloc_def == operand_idx) {
                is_valloc = true;
                break;
            };
            if (!is_valloc) return false;
            try init_replay.append(gpa, inst);
            continue;
        }
    }
    // prologue (isomorphic with the main road): casted/pc_ptr/base + dispatch + label0.
    const frame_access = try emitFrameAccess(&writer, frame_ptr_ref, frame_aref, u32_ptr_ref, usize_ref);
    const casted_idx = frame_access.casted_idx;
    const pc_ptr_idx = frame_access.pc_ptr_idx;
    const base_idx = frame_access.base_idx;
    try z_main.appendSlice(gpa, &.{ casted_idx, pc_ptr_idx, base_idx });
    const dispatch = try emitEntryDispatch(
        &writer,
        pc_ptr_idx.toRef(),
        base_idx.toRef(),
        u32_ref,
        usize_ref,
        dispatch_ids.items,
    );
    // var framing rewrite (isomorphic with main-road params-take-frame: old alloc ->
    // entry slot pointer, full flat replacement). field_ptr must land before dispatch (entry
    // zone): definitions after dispatch don't dominate resume 1 which resume jumps to directly
    // (sibling BBs at the same level as indirectbr targets); the LLVM verifier judges no
    // dominance. casted/base already sit before dispatch, no obstacle.
    {
        var walker = RefWalker{ .sema = sema };
        for (loop_site.alloc_defs.items, 0..) |alloc_def, alloc_idx| {
            const var_field: u32 = var_base + @as(u32, @intCast(alloc_idx));
            const var_ty = loop_site.alloc_tys.items[alloc_idx];
            const var_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(var_ty)).toIntern());
            const field_ptr = try writer.appendFieldPtr(var_ptr_ref, casted_idx.toRef(), var_field);
            try z_main.append(gpa, field_ptr);
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |cursor| {
                const user: Air.Inst.Index = @enumFromInt(cursor);
                if (user == alloc_def) continue;
                const outcome = try walker.visit(user, .{
                    .replace = .{ .old = alloc_def, .new = field_ptr.toRef() },
                });
                if (!outcome.ok) return false;
            }
        }
    }
    try z_main.appendSlice(gpa, &.{
        dispatch.pc_idx, dispatch.pc_wide_idx, dispatch.jump_target_idx, dispatch.dispatch_idx,
    });
    try z_main.append(gpa, try writer.appendZLabel(0));
    // Replay var init (once on first entry after label0; resume pc>=1 jumps straight to
    // Resume 1 past this, semantics conserved).
    try z_main.appendSlice(gpa, init_replay.items);
    // New loop body (body-shape fast path, final form): = [leading block, dbg*, setup,
    // Resume 1 label, re-derive, call, cmp, cond_br{then:[store pc + jump EXIT] divergent,
    // else:[tail code, repeat]} continuing]. Semantics: first entry / every done-round
    // continues in order from the loop head - the leading early-exit block recomputes
    // (break out of wrap); setup re-runs every round (fresh child call); resume 1 labeled after
    // setup - resume dispatches straight to resume 1, skipping the leading block and setup
    // (re-calling the child, not re-running), isomorphic with arm-shape loop
    // lowerCompLoop. Tail code (k+=1) + repeat land in the cond_br else arm (done
    // continues; native cond_br arms each form their own LLVM BB, no no-BB/dominance
    // problem); the then arm diverges (store pc + jump EXIT). Slice hygiene: arm_owned is
    // an owned snapshot; fetch tags/datas live per item during appends.
    var then_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer then_arm.deinit(gpa);
    // (1) leading block + arm-head dbg (arm_owned[0..pos]; the gate already guarantees
    // only block/dbg) -> new_body.
    for (loop_site.arm_owned.items[0..loop_site.marker_pos]) |member| {
        const tag = tagOf(sema, member);
        if (tag == .block or isDbgDecoration(tag)) {
            try then_arm.append(gpa, member);
            continue;
        }
        return false; // Front-segment other shapes -> explicitly rejected (no silent resurrection)
    }
    // setup (child pc=0 + args stored into the child frame; first entry executes in
    // order, re-entry dispatches past; re-running every round = a fresh child call).
    const setup_child_ptr = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        casted_idx.toRef(),
        child_slot,
    );
    const setup_child_typed = try writer.appendBitcast(
        Air.internedToRef((try pt.singleMutPtrType(loop_site.child_ty)).toIntern()),
        setup_child_ptr.toRef(),
    );
    const setup_child_pc_ptr = try writer.appendFieldPtr(u32_ptr_ref, setup_child_typed.toRef(), z_frame_field_pc);
    const setup_child_pc_store = try writer.appendStore(setup_child_pc_ptr.toRef(), zero_u32);
    try then_arm.appendSlice(gpa, &.{ setup_child_ptr, setup_child_typed, setup_child_pc_ptr, setup_child_pc_store });
    for (loop_site.args.items, 0..) |arg_ref, arg_idx| {
        const arg_ty = Type.fromInterned(loop_site.ptypes.items[arg_idx]);
        const param_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(arg_ty)).toIntern()),
            setup_child_typed.toRef(),
            @intCast(1 + arg_idx),
        );
        const store = try writer.appendStore(param_ptr.toRef(), arg_ref);
        try then_arm.appendSlice(gpa, &.{ param_ptr, store });
    }
    // Resume 1 (re-entry section; setup values don't dominate on re-entry - child slots + task
    // all freshly derived).
    try then_arm.append(gpa, try writer.appendZLabel(z_resume_label_id));
    const resume_child_ptr = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        casted_idx.toRef(),
        child_slot,
    );
    const resume_child_typed = try writer.appendBitcast(
        Air.internedToRef((try pt.singleMutPtrType(loop_site.child_ty)).toIntern()),
        resume_child_ptr.toRef(),
    );
    try then_arm.appendSlice(gpa, &.{ resume_child_ptr, resume_child_typed });
    const child_any = try writer.appendBitcast(
        Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
        resume_child_typed.toRef(),
    );
    try then_arm.append(gpa, child_any);
    const call = try compChildCall(
        pt, sema, &writer, loop_site.callee_ref, loop_site.args.items,
        task_arg_idx.toRef(), child_any.toRef(), null_opt,
    );
    try then_arm.append(gpa, call);
    const cmp = try writer.appendCmpEq(call.toRef(), yielded_ref);
    try then_arm.append(gpa, cmp);
    const pc_field_ptr = try writer.appendFieldPtr(u32_ptr_ref, casted_idx.toRef(), z_frame_field_pc);
    const resume_addr = try writer.appendZLabelAddr(z_resume_label_id, usize_ref);
    const pc_offset = try writer.appendSub(resume_addr.toRef(), base_idx.toRef());
    const pc_offset32 = try writer.appendTrunc(u32_ref, pc_offset.toRef());
    const pc_store = try writer.appendStore(pc_field_ptr.toRef(), pc_offset32.toRef());
    // (4) routing: native cond_br (then diverges / else continues; arms each form their
    // own LLVM BB, tail code/repeat landing in the else arm has no no-BB problem; cmp
    // defined before both arms so dominance holds). then = [store pc + jump EXIT];
    // else = arm-tail original code (post-marker tail code: k+=1 class load/add/store +
    // dbg + repeat; call/block/br other shapes -> explicitly rejected, no silent
    // resurrection).
    const then_exit = try writer.appendZBr(z_exit_id);
    var else_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer else_arm.deinit(gpa);
    for (loop_site.arm_owned.items[loop_site.marker_pos + 1 ..]) |member| {
        const tag = tagOf(sema, member);
        if (member == loop_site.marker or member == inner) continue;
        if (tag == .repeat or isDbgDecoration(tag) or tag == .load or
            tag == .store or tag == .store_safe or compPureData(tag)) {
            try else_arm.append(gpa, member);
            continue;
        }
        return false; // Tail-code other shapes (call/block/br...) -> explicitly rejected
        // (no silent resurrection)
    }
    const suspend_br = try writer.appendCondBr(
        cmp.toRef(), &.{ pc_field_ptr, resume_addr, pc_offset, pc_offset32, pc_store, then_exit }, else_arm.items,
    );
    try then_arm.append(gpa, suspend_br);
    // Write back the loop payload: replace the whole fresh body (skeleton member indices
    // rebuilt; the loop instruction payload points back).
    {
        const fresh_loop = airViewOf(sema);
        const loop_extra = fresh_loop.extraData(
            Air.Block,
            dataOf(sema, loop_site.loop_body).ty_pl.payload,
        );
        const orig_loop_body = borrowBody(sema, loop_extra.end, loop_extra.data.body_len);
        if (orig_loop_body.len != loop_site.arm_len) return false;
        if (orig_loop_body.at(loop_site.marker_pos) != loop_site.marker) return false;
        const new_block_extra = try sema.addExtra(Air.Block{ .body_len = @intCast(then_arm.items.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, then_arm.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm.items));
        setPayload(sema, loop_site.loop_body, new_block_extra);
    }
    // Main road: append the wrap container as-is (skeleton untouched).
    try z_main.append(gpa, loop_site.wrap);
    // Tail (loop exit -> jump DONE + twin tails; isomorphic with arm-shape loop).
    const tail_jump = try writer.appendZBr(z_done_id);
    const done_label = try writer.appendZLabel(z_done_id);
    try z_main.appendSlice(gpa, &.{ tail_jump, done_label });
    const done_ret = try writer.appendRet(done_ref);
    try z_main.append(gpa, done_ret);
    const exit_label = try writer.appendZLabel(z_exit_id);
    const yield_ret = try writer.appendRet(yielded_ref);
    try z_main.appendSlice(gpa, &.{ exit_label, yield_ret });
    try writer.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const owner_nav = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(owner_nav)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-loopbody", .{func_index});
    return true;
}
// ==== Part 13: survey types + plantSurveyShape ====
/// plant-comp: straight-line multi-z_call (void children) re-drive emission. void R single
/// station; non-void R (result tail store) + pure data segments around stations; ordinary
/// `.call` inside segments. Post-deliveness, post-segment code emits physically once per
/// segment (segments[k] lands in the else_k arm as-is), single definition single kill;
/// cross-segment uses/args spill to frame slots (val-spill); LLVM true dominance holds
/// naturally, no per-chain cloning needed. Shape gate (zero mutation; other shapes ->
/// false explicitly rejected, no rollback, zero matrix risk):
/// top level N>=1 z_call + single tail ret + everything else only arg/save/dbg/
/// pure-segments/store; void children; markers have no non-dbg use points; no alloc; no
/// control-flow containers; walker all-ok pre-verified (rewrite section fail-fast, see
/// below). Emission (flat main body, no wrap): [passthrough]
/// prologue(casted/pc_ptr/base/param loads) dispatch [label 0] pre setup_1 [label resume_1]
/// call_1 + cmp + cond{then:[store pc + jump EXIT] else:[segments_1 setup_2 [label resume_2] call_2
/// + cmp + cond{then:.. else:[.. last-station post + store? + jump DONE]}]} [label DONE,
/// ret done] [label EXIT, ret yielded]. Re-drive: resume dispatch -> resume_k re-calls child k
/// (child frame persistent + child-internal dispatch, idempotent); first entry does
/// setup_1 via 0.
const ZSite = struct {
    marker: Air.Inst.Index,
    /// inner native call (arg census source; the segment-source arg gate uses it to
    /// tell inner call sites apart).
    inner: Air.Inst.Index,
    callee_ref: Air.Inst.Ref,
    callee_func_idx: InternPool.Index,
    args: std.ArrayListUnmanaged(Air.Inst.Ref),
    ptypes: std.ArrayListUnmanaged(InternPool.Index),
    child_ty: Type,
    /// Child user R (marker expression type; void = void child). Non-void stations
    /// alloc stack slots (below).
    child_r_ty: Type,
    /// This station's result stack alloc (prologue exact R; required for non-void
    /// stations, null for void stations).
    alloc: ?Air.Inst.Index = null,
};

const ZArmSite = struct {
    owner: Air.Inst.Index, // cond_br container (top-level direct)
    then_arm: bool, // true = then arm, false = else arm
    marker: Air.Inst.Index,
    inner: Air.Inst.Index,
    callee_ref: Air.Inst.Ref,
    callee_func_idx: InternPool.Index,
    args: std.ArrayListUnmanaged(Air.Inst.Ref),
    ptypes: std.ArrayListUnmanaged(InternPool.Index),
    child_ty: Type,
    child_r_ty: Type,
    // The arm returns the station result: the child writes into the function result
    // location and the arm road leaves through DONE without the constant store.
    delivers: bool,
    // Set when the arm stores the station result into a local instead of returning it:
    // the container tail then returns that local (the load-tail shape).
    delivery_slot: ?Air.Inst.Index = null,
};

const ZSpillUse = struct { user: Air.Inst.Index, value: Air.Inst.Index };
const ZSpillMark = struct { marker: Air.Inst.Index, site_idx: usize };

/// A catch-join container whose fallible producer is a station: a non-void `block`
/// joining the payload road and the catch-fallback road over one in-container `z_call`.
/// The survey registers the station as an ordinary top-level site and routes the
/// container into the segment flow; emission drops the station and the hoisted
/// argument prefix from the rebuilt container body (their uses read the earlier
/// segment's values and the station spill slot by then).
const CatchJoin = struct {
    container: Air.Inst.Index,
    station: Air.Inst.Index,
};

/// Plant survey session: shape-decoding products (built through the gate/survey
/// section, consumed by the rewrite + assembly sections and the terminal shape
/// functions). Owning container: one deinit at the plant head replaces the per-table
/// defers of the old flat body - rejections happen at any depth and session cleanup
/// always runs, so no gate needs to reason about partial table state.
const PlantSurvey = struct {
    // Head decode (products the assembly reads back).
    result_ty: Type = undefined,
    user_count: u32 = undefined,
    task_arg: ?Air.Inst.Index = null,
    result_arg: ?Air.Inst.Index = null,
    // Shape decisions + partition products.
    z_ret: Air.Inst.Index = undefined,
    z_ret_value: ?Air.Inst.Ref = null,
    /// Admitted load-tail delivery load (the tail ret operand). The post-segment partition
    /// gate admits this one load, and the admission walk proved nothing else reads it.
    load_tail: ?Air.Inst.Index = null,
    pre_station_count: usize = 0,
    has_join_station: bool = false,
    has_sink_station: bool = false,
    early_exit: ?ZEarlyExit = null,
    max_child_ty: Type = undefined,
    task_ty: Type = undefined,
    pre_segment_code: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    pre_tail_code: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    owned_main_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    // Collected tables.
    sites: std.ArrayListUnmanaged(ZSite) = .empty,
    pre_code: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    early_rets: std.ArrayListUnmanaged(ZEarlyRet) = .empty,
    nested_exits: std.ArrayListUnmanaged(NestedExit) = .empty,
    z_task_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    segments: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
    spill_values: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    spill_uses: std.ArrayListUnmanaged(ZSpillUse) = .empty,
    zspill_marks: std.ArrayListUnmanaged(ZSpillMark) = .empty,
    arm_sites: std.ArrayListUnmanaged(ZArmSite) = .empty,
    /// Top-level blocks admitted as pure flow containers (routed verbatim as flow
    /// members, see pureFlowContainerOk): the cond-collect pass must leave them alone
    /// (their internal conditional is already opaque flow, not an arm shape).
    pure_containers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Catch-join containers over a station (see CatchJoin): routed into the segment
    /// flow by the main scan; the cond-collect pass and the segment-membership test
    /// treat their interiors as the container's own position.
    catch_joins: std.ArrayListUnmanaged(CatchJoin) = .empty,
    /// Return-dispatch tail (see RetDispatch): Sema's `return <dynamic error union>`
    /// lowering. The dispatch cond rides the last segment; emission converges both arm
    /// rets into a join block, and the terminal delivery stores the value. At most one
    /// per function (it is terminal).
    ret_dispatch: ?RetDispatch = null,
    loop_site: ?ZLoopSite = null,
    switch_site: ?ZSwitchSite = null,
    straight_allocs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    straight_tys: std.ArrayListUnmanaged(Type) = .empty,

    fn deinit(self: *PlantSurvey, gpa: std.mem.Allocator) void {
        for (self.sites.items) |*site| {
            site.args.deinit(gpa);
            site.ptypes.deinit(gpa);
        }
        self.sites.deinit(gpa);
        self.pre_code.deinit(gpa);
        for (self.early_rets.items) |*early_ret| early_ret.tasks.deinit(gpa);
        self.early_rets.deinit(gpa);
        self.nested_exits.deinit(gpa);
        self.catch_joins.deinit(gpa);
        self.z_task_defs.deinit(gpa);
        for (self.segments.items) |*segment| segment.deinit(gpa);
        self.segments.deinit(gpa);
        self.spill_values.deinit(gpa);
        self.spill_uses.deinit(gpa);
        self.zspill_marks.deinit(gpa);
        for (self.arm_sites.items) |*arm_site| {
            arm_site.args.deinit(gpa);
            arm_site.ptypes.deinit(gpa);
        }
        self.arm_sites.deinit(gpa);
        self.pure_containers.deinit(gpa);
        self.straight_allocs.deinit(gpa);
        self.straight_tys.deinit(gpa);
        self.pre_segment_code.deinit(gpa);
        self.pre_tail_code.deinit(gpa);
        self.owned_main_body.deinit(gpa);
        if (self.loop_site) |*loop_site| {
            loop_site.args.deinit(gpa);
            loop_site.ptypes.deinit(gpa);
            loop_site.alloc_defs.deinit(gpa);
            loop_site.alloc_tys.deinit(gpa);
            loop_site.arm_owned.deinit(gpa);
            loop_site.cross_defs.deinit(gpa);
            loop_site.cross_tys.deinit(gpa);
            loop_site.pre_body.deinit(gpa);
            loop_site.post_body.deinit(gpa);
        }
        if (self.switch_site) |*switch_site| {
            for (switch_site.arms.items) |*arm| {
                arm.args.deinit(gpa);
                arm.ptypes.deinit(gpa);
                arm.arm_owned.deinit(gpa);
            }
            switch_site.arms.deinit(gpa);
        }
    }
};

/// Shape survey + gates for the comp plant (read-only up to the rewrite point: every
/// return false rejects the shape with zero AIR mutation; all tables live in the
/// caller-owned PlantSurvey, whose deinit covers any rejection depth). Loop-body fast
/// shapes return .fast_loop and the caller invokes lowerCompLoopBodyFast after the
/// survey (the survey itself grows nothing - its tags/datas borrows stay stable by
/// construction, R5-verified); on true the caller assembles from survey.
/// Plant survey outcome (three explicit exits instead of the old bool+fall-through):
/// rejected = out of comp scope, caller reports false; fast_loop = a loop fast shape
/// admitted, caller lowers it via lowerCompLoopBodyFast on the survey loop_site;
/// proceed = survey passed, caller assembles from survey.
const PlantSurveyOutcome = union(enum) {
    rejected,
    fast_loop,
    proceed,
};

// Admit nested if-blocks inside a loop suspend-arm tail (read-only, zero mutation;
// false keeps the gate rejecting). The admitted block travels whole into the arm tail
// (assembly carries arm items verbatim; the flat rewrite scan already visits body
// members, so var-framing covers them with no walker change). Admit iff single-level
// control (direct members pure-data/load/store/dbg/br plus one level of cond_br),
// every inner br targets the block itself (self-contained if/else, no escape edges
// into the rebuilt arm), and every member operand is resume-road safe: constants,
// .arg, registered var-allocs (the rewrite swaps their users to dominating frame
// slots), in-subtree defs, or arm-tail defs before the block (same-iteration values).
// Head-defined or outside-arm values would be use-before-def on the resume road (the
// head is skipped past R1) and stay rejected; generalizing that is crossing-spill
// work, not this gate.
fn loopArmNestedBlockOk(
    sema: *const Sema,
    outer_block: Air.Inst.Index,
    arm: []const Air.Inst.Index,
    block_pos: usize,
    loop_site: *const ZLoopSite,
) Zcu.SemaError!bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const gpa = sema.gpa;
    const block_payload = datas[@intFromEnum(outer_block)].ty_pl.payload;
    const block_extra = airViewOf(sema).extraData(Air.Block, block_payload);
    const block_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
    var walker = FindWalker{ .sema = sema };
    var safe: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer safe.deinit(gpa);
    // Prologue-dominated roots (.arg is always live) plus registered var-allocs
    // (their users become frame-slot refs under the rewrite).
    const inst_count: u32 = @intCast(sema.air_instructions.len);
    for (0..inst_count) |cursor| {
        if (tags[cursor] == .arg) safe.put(gpa, @enumFromInt(cursor), {}) catch return false;
    }
    for (loop_site.alloc_defs.items) |alloc_def| safe.put(gpa, alloc_def, {}) catch return false;
    // Crossing defs verify as safe (their nested uses are rewritten to the R1 reloads).
    for (loop_site.cross_defs.items) |cross_def| safe.put(gpa, cross_def, {}) catch return false;
    // Arm-tail defs before the block (same linear region, order preserved into the
    // rebuilt arm; refs to later tail would be forward refs). The marker and inner
    // call are filtered from emission and must never be referenced.
    for (arm[loop_site.marker_pos + 1 .. block_pos]) |tail_inst| {
        if (tail_inst == loop_site.marker or tail_inst == loop_site.inner) continue;
        safe.put(gpa, tail_inst, {}) catch return false;
    }
    var member_scan = block_body.cursor();
    while (member_scan.next()) |member| {
        const member_tag = tags[@intFromEnum(member)];
        const admitted = switch (member_tag) {
            .store, .store_safe, .br, .cond_br => true,
            else => compPureData(member_tag),
        };
        if (!admitted) return false;
        if (member_tag == .br) {
            if (datas[@intFromEnum(member)].br.block_inst != outer_block) return false;
        }
        if (member_tag == .cond_br) {
            if (!try nestedCondArmsOk(sema, member, outer_block, &walker, &safe)) return false;
        }
        const outcome = try walker.visit(member, .{ .verify = &safe });
        if (!outcome.ok) return false;
        safe.put(gpa, member, {}) catch return false;
    }
    return true;
}

// Check one-level cond arms inside an admitted nested block (read-only; shares the caller's
// safe set: arm members verify in order against it, then leave it -- defs local to one
// arm must not leak into the other arm or past the cond).
fn nestedCondArmsOk(
    sema: *const Sema,
    cond: Air.Inst.Index,
    outer_block: Air.Inst.Index,
    walker: *FindWalker,
    safe: *std.AutoHashMapUnmanaged(Air.Inst.Index, void),
) Zcu.SemaError!bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const gpa = sema.gpa;
    const cond_extra = airViewOf(sema).extraData(
        Air.CondBr,
        datas[@intFromEnum(cond)].pl_op.payload,
    );
    const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    const else_body = borrowBody(
        sema,
        cond_extra.end + cond_extra.data.then_body_len,
        cond_extra.data.else_body_len,
    );
    for ([2]BodyRef{ then_body, else_body }) |arm_body| {
        var arm_added: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer arm_added.deinit(gpa);
        var arm_scan = arm_body.cursor();
        while (arm_scan.next()) |arm_inst| {
            const arm_tag = tags[@intFromEnum(arm_inst)];
            const admitted = switch (arm_tag) {
                .store, .store_safe, .br => true,
                else => compPureData(arm_tag),
            };
            if (!admitted) return false;
            if (arm_tag == .br) {
                if (datas[@intFromEnum(arm_inst)].br.block_inst != outer_block) return false;
            }
            const outcome = try walker.visit(arm_inst, .{ .verify = safe });
            if (!outcome.ok) return false;
            arm_added.append(gpa, arm_inst) catch return false;
            safe.put(gpa, arm_inst, {}) catch return false;
        }
        for (arm_added.items) |arm_inst| _ = safe.remove(arm_inst);
    }
    return true;
}

// Compute resume-road crossings for a loop suspend arm (read-only except filling
// loop_site.cross_defs; false keeps the gate rejecting). A head def (pre-marker value) used
// at/after the marker needs a frame slot: the head is skipped on the resume road while
// the call args and tail still run. Head-local-only defs need no slot; uses outside
// the head/tail/args surface (cond code, else arm, function tail) stay rejected -
// nothing dominates them on the resume road. Assembly stores each crossing at head end
// and reloads it in the R1 zone (setup keeps the head originals, the call site and
// tail take the reloads).
fn loopArmCrossingsOk(
    sema: *const Sema,
    arm: []const Air.Inst.Index,
    loop_site: *ZLoopSite,
) Zcu.SemaError!bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const gpa = sema.gpa;
    // Head value-def candidates (pre-marker, non-decoration; allocs stay top-level
    // under var-framing and never spill; non-pure head members die at the discipline
    // loop below, not crossing business).
    var candidates: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer candidates.deinit(gpa);
    for (arm[0..loop_site.marker_pos]) |head_inst| {
        const head_tag = tags[@intFromEnum(head_inst)];
        switch (head_tag) {
            .dbg_stmt, .dbg_empty_stmt, .alloc, .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
            else => {},
        }
        // The capture payload is not pure data (safety-checked unwrap) but is the
        // canonical crossing def; everything else non-pure dies at the discipline
        // loop below, not crossing business.
        if (!loopArmDataOk(head_tag) and head_tag != .optional_payload) continue;
        candidates.append(gpa, head_inst) catch return false;
    }
    // Loop-body pre-code defs are skipped on the resume road exactly like the arm head
    // (for-desugar index load class), so the same spill rule applies to them.
    for (loop_site.pre_body.items) |pre_inst| {
        const pre_tag = tags[@intFromEnum(pre_inst)];
        switch (pre_tag) {
            .dbg_stmt, .dbg_empty_stmt, .alloc, .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
            else => {},
        }
        if (!loopArmDataOk(pre_tag)) continue;
        candidates.append(gpa, pre_inst) catch return false;
    }
    if (candidates.items.len == 0) return true;
    // Post-marker use surface: tail items plus one level of nested members (the exact
    // shape the admission gate allows: direct members plus single-level cond arms).
    var tail_members: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer tail_members.deinit(gpa);
    for (arm[loop_site.marker_pos + 1 ..]) |tail_inst| {
        if (tail_inst == loop_site.marker or tail_inst == loop_site.inner) continue;
        if (tags[@intFromEnum(tail_inst)] == .block) {
            const block_payload = datas[@intFromEnum(tail_inst)].ty_pl.payload;
            const block_extra = airViewOf(sema).extraData(Air.Block, block_payload);
            const block_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
            var tail_scan = block_body.cursor();
            while (tail_scan.next()) |member| {
                tail_members.append(gpa, member) catch return false;
                if (tags[@intFromEnum(member)] != .cond_br) continue;
                const cond_extra = airViewOf(sema).extraData(
                    Air.CondBr,
                    datas[@intFromEnum(member)].pl_op.payload,
                );
                const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
                const else_body = borrowBody(
                    sema,
                    cond_extra.end + cond_extra.data.then_body_len,
                    cond_extra.data.else_body_len,
                );
                for ([2]BodyRef{ then_body, else_body }) |arm_body| {
                    var arm_scan = arm_body.cursor();
                    while (arm_scan.next()) |arm_inst| tail_members.append(gpa, arm_inst) catch return false;
                }
            }
            continue;
        }
        tail_members.append(gpa, tail_inst) catch return false;
    }
    // Loop-body post-code joins the use surface (the for-desugar increment reads the
    // pre-code index, which the resume road skips).
    for (loop_site.post_body.items) |post_inst| tail_members.append(gpa, post_inst) catch return false;
    // Cond block members: entry-road-only uses (the resume road re-enters past the cond
    // computation), so they never demand a reload.
    const cond_block_extra = airViewOf(sema).extraData(
        Air.Block,
        datas[@intFromEnum(loop_site.loop_body)].ty_pl.payload,
    );
    const cond_members = borrowBody(sema, cond_block_extra.end, cond_block_extra.data.body_len);
    var walker = FindWalker{ .sema = sema };
    for (candidates.items) |head_inst| {
        var used_after = false;
        for (loop_site.args.items) |call_arg| {
            if (call_arg.toIndexAllowNone()) |arg_idx| if (arg_idx == head_inst) {
                used_after = true;
                break;
            };
        }
        if (!used_after) for (tail_members.items) |tail_inst| {
            const tail_outcome = try walker.visit(tail_inst, .{ .find = head_inst });
            if (!tail_outcome.ok) return false;
            if (tail_outcome.found) {
                used_after = true;
                break;
            }
        };
        if (!used_after) continue;
        // Outside-use check: any non-decoration user outside the head/tail/args
        // surface stays rejected (the inner call's arg refs are counted above).
        const inst_count: u32 = @intCast(sema.air_instructions.len);
        for (0..inst_count) |cursor| {
            const user: Air.Inst.Index = @enumFromInt(cursor);
            if (user == head_inst) continue;
            const outer_outcome = try walker.visit(user, .{ .find = head_inst });
            if (!outer_outcome.ok) return false;
            if (!outer_outcome.found) continue;
            const user_tag = tags[@intFromEnum(user)];
            switch (user_tag) {
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                else => {},
            }
            if (user == loop_site.inner) continue;
            var in_surface = false;
            for (arm[0..loop_site.marker_pos]) |member| if (member == user) {
                in_surface = true;
                break;
            };
            if (in_surface) continue;
            for (tail_members.items) |member| if (member == user) {
                in_surface = true;
                break;
            };
            if (in_surface) continue;
            for (loop_site.pre_body.items) |member| if (member == user) {
                in_surface = true;
                break;
            };
            if (in_surface) continue;
            var surface_scan = cond_members.cursor();
            while (surface_scan.next()) |member| if (member == user) {
                in_surface = true;
                break;
            };
            if (in_surface) continue;
            return false;
        }
        loop_site.cross_defs.append(gpa, head_inst) catch return false;
    }
    return true;
}

/// Load-tail delivery admission: every arm stores the station result into one local and
/// the container tail returns that local. The arms hand the child the function result
/// location, so neither the arm stores nor the tail load run, which leaves the local
/// write-only from the program's point of view. Admission therefore has to prove the
/// local has no other reader: the walk below visits the reachable body and admits a
/// reference to the local only from the tail load, a debug decoration, or a store that
/// writes through the local pointer (a write is unobservable once every road delivers
/// the child result). An escaping pointer value or any other use could observe the stale
/// slot, so it rejects (conservative: false rejects only).
fn admitLoadTailDelivery(
    sema: *const Sema,
    survey: *PlantSurvey,
    ret_operand_idx: Air.Inst.Index,
) bool {
    // Two arm roads deliver; a station-less road has no store and cannot write the local.
    if (survey.arm_sites.items.len != 2) {
        log.debug("load-tail decline step=arm-count count={d}", .{survey.arm_sites.items.len});
        return false;
    }
    const tags = sema.air_instructions.items(.tag);
    if (tags[@intFromEnum(ret_operand_idx)] != .load) {
        log.debug("load-tail decline step=ret-operand-at tag={s}", .{@tagName(tags[@intFromEnum(ret_operand_idx)])});
        return false;
    }
    // Every arm has to deliver through the same local.
    var slot: ?Air.Inst.Index = null;
    for (survey.arm_sites.items) |arm_site| {
        const arm_slot = arm_site.delivery_slot orelse {
            log.debug("load-tail decline step=arm-slot-missing", .{});
            return false;
        };
        if (slot) |known| {
            if (known != arm_slot) {
                log.debug("load-tail decline step=arm-slot-mismatch", .{});
                return false;
            }
        } else slot = arm_slot;
    }
    const slot_idx = slot orelse {
        log.debug("load-tail decline step=no-slot", .{});
        return false;
    };
    if (tags[@intFromEnum(slot_idx)] != .alloc) {
        log.debug("load-tail decline step=slot-not-alloc tag={s}", .{@tagName(tags[@intFromEnum(slot_idx)])});
        return false;
    }
    // Tail region: the load feeds the tail ret with decorations in between only.
    const main_body = airViewOf(sema).getMainBody();
    var tail_load_pos: ?usize = null;
    for (main_body, 0..) |member, pos| {
        if (member == ret_operand_idx) tail_load_pos = pos;
    }
    const load_pos = tail_load_pos orelse {
        log.debug("load-tail decline step=load-outside-main", .{});
        return false;
    };
    for (main_body[load_pos + 1 ..]) |member| {
        if (member == survey.z_ret) continue; // the tail ret closes the body (checked above)
        if (!isAnyDbgDecoration(tags[@intFromEnum(member)])) {
            log.debug("load-tail decline step=tail-member tag={s}", .{@tagName(tags[@intFromEnum(member)])});
            return false;
        }
    }
    if (!loadTailRefOk(sema, slot_idx, ret_operand_idx, survey.z_ret, main_body, 0)) {
        log.debug("load-tail decline step=ref-walk slot={d}", .{@intFromEnum(slot_idx)});
        return false;
    }
    survey.load_tail = ret_operand_idx;
    return true;
}

/// Whitelist walk behind admitLoadTailDelivery: a reachable member may reference the
/// local only as the tail load, a debug decoration, or a write through the local
/// pointer. Nested block / loop / cond bodies are visited too (depth capped like the
/// marker DFS; past the cap the shape conservatively rejects).
fn loadTailRefOk(
    sema: *const Sema,
    slot: Air.Inst.Index,
    tail_load: Air.Inst.Index,
    tail_ret: Air.Inst.Index,
    body: []const Air.Inst.Index,
    depth: usize,
) bool {
    if (depth > 8) return false;
    const slot_ref = slot.toRef();
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    for (body) |member| {
        const member_tag = tags[@intFromEnum(member)];
        if (!isAnyDbgDecoration(member_tag)) {
            var references = false;
            var write_through = false;
            if (member_tag == .store or member_tag == .store_safe) {
                const bin = datas[@intFromEnum(member)].bin_op;
                if (bin.rhs == slot_ref) {
                    references = true; // the pointer value itself escapes
                } else if (bin.lhs == slot_ref) {
                    write_through = true;
                }
            } else {
                var walker = FindWalker{ .sema = sema };
                const outcome = walker.visit(member, .{ .find = slot }) catch return false;
                if (!outcome.ok) return false;
                references = outcome.found;
            }
            if (member == tail_load) {
                if (!references) return false; // the tail load has to read the local
            } else if (references and !write_through) return false;
            // The tail load feeds the tail ret and nothing else: any other reader would
            // observe the local the arm delivery bypassed.
            if (member != tail_load and member != tail_ret) {
                var load_walker = FindWalker{ .sema = sema };
                const load_outcome = load_walker.visit(member, .{ .find = tail_load }) catch return false;
                if (!load_outcome.ok) return false;
                if (load_outcome.found) return false;
            }
        }
        switch (member_tag) {
            .block, .loop => {
                const block_extra = view.extraData(Air.Block, datas[@intFromEnum(member)].ty_pl.payload);
                const child_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
                if (!loadTailRefOk(sema, slot, tail_load, tail_ret, child_body.get(), depth + 1)) return false;
            },
            .cond_br => {
                const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(member)].pl_op.payload);
                const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
                if (!loadTailRefOk(sema, slot, tail_load, tail_ret, then_body.get(), depth + 1)) return false;
                const else_body = borrowBody(
                    sema,
                    cond_extra.end + cond_extra.data.then_body_len,
                    cond_extra.data.else_body_len,
                );
                if (!loadTailRefOk(sema, slot, tail_load, tail_ret, else_body.get(), depth + 1)) return false;
            },
            else => {},
        }
    }
    return true;
}


fn plantSurveyShape(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema_mut: *Sema,
    survey: *PlantSurvey,
) Zcu.SemaError!PlantSurveyOutcome {
    // Survey reads go through the const shadow (compiler-enforced zero mutation).
    // sema_mut reaches only resolveValue (upstream query, appends no AIR) and pure
    // helpers; the loop fast path delegates to the caller, so this function grows no
    // AIR table and every borrow below is stable by construction (R5-verified).
    const sema: *const Sema = sema_mut;
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(func_index);
    // comp user return R (three-level lookup isomorphic with leaf; Sema zRecordUserRetTy
    // dual-key registration, see Sema.zig). miss -> false (zero mutation; diagnostics: a
    // missing result_ty line at the gate head means this cause, see the note above).
    survey.result_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_user_ret_types.get(func_index)) |ret_idx| break :blk .fromInterned(ret_idx);
        if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |ret_idx|
            break :blk .fromInterned(ret_idx);
        if (func.generic_owner != .none) {
            const generic_owner_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(generic_owner_nav)))) |ret_idx|
                break :blk .fromInterned(ret_idx);
        }
        return .rejected;
    };
    log.debug("comp survey func={} stage=ret-ty", .{@intFromEnum(func_index)});
    // This function admits both void and non-void result_ty (non-void takes the result tail
    // store, see assembly). Decode the main body + shape gate (read-only).
    // Incoming AIR sanity first: Sema's product is the input to every read below, so a body
    // list it corrupted over stale capacity must fail loud here, not deep inside the pass.
    verifyIncomingAir(sema);
    var main_body = airViewOf(sema).getMainBody(); // var-ified (re-pointed after container normalization)
    // The pre-normalization scans run while guard normalization can still move `air_extra`, so
    // they read through a handle; `main_body` itself re-points at the owned list below.
    const main_pre = bodyRefOf(sema, main_body);
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    var arg_count: u32 = 0;
    var arg_scan = main_pre.cursor();
    while (arg_scan.next()) |inst| {
        if (tags[@intFromEnum(inst)] == .arg) arg_count += 1;
    }
    if (arg_count < z_hidden_param_count) return .rejected;
    survey.user_count = arg_count - z_hidden_param_count;
    var ret_inst: ?Air.Inst.Index = null;
    var dispatch_ret: ?Air.Inst.Index = null;
    var seen: u32 = 0;
    // Multi-station + segmentation (pre = before the first station; segments[k] = pure/stores
    // after station k; segments[N-1] is post). In-arm sites (arm_sites: z_call directly
    // inside cond arms; R = in-arm in-place re-drive, done continues naturally).
    // Early-exit container expansion table (collect-time read-only validation,
    // placeholders into pre/segments; expanded inside the segment flow at emission).
    // z_task defs (comp side: never enter the segment flow; users must be absorbed by the
    // early-exit container chain, uniformly verified after the gate; the emission chain
    // head derives bitcast(task_arg) per container - the task_arg entry parameter
    // dominates everything).
    // Normalization buffer (container inlining owned resident; main_body re-points at its
    // items).
    var norm_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer norm_body.deinit(gpa);
    // Val-spill registration (owned): segment values of cross-segment use points (deduped)
    // + per-use (user, val). Slots = registration order; allocation in spill_base
    // (after child/result slots).
    // Marker-spill registration: every use point of non-void markers registers
    // (including inside this station's segment; emission picks by cross-segment-or-not).
    // In-arm site table (single z_call directly inside cond arms; other shapes rejected
    // at the gate section).
    // Straight-line fast path (pure straight: top-level N>=1 z_call + tail ret; arm shapes
    // (including mixed) must not enter - the arm path below lowers them;
    // a top-level z_call hit means not purely straight -> false (other shapes -> false
    // explicitly rejected, legacy lowering removed). Zero mutation: every try/append in this
    // switch happens after the arm-path decision; straight-line decode failure means
    // false. Gate-head diagnostics (locating silent-false from result_ty three-level-lookup
    // miss; always runs, zero production impact).
    // Container normalization (zero-mutation continued): Sema wraps ifs of condition-bit
    // calls into multi-statement blocks (block{..., z_call B, cond}; bnd-zcall-in-cond
    // proves blk5=[dbg,z_call,cond]); the main scan only recognizes top-level markers, so
    // inline-expand here containers of "last-item cond + remaining straight code"
    // (single-cond blocks keep the old single-layer skip, untouched). Expansion gate: the
    // block must directly contain a z_call (pre-station necessity; expanding marker-less
    // pure ifs (like early-ret's if(!c)return) would break the downstream arm container
    // single-layer skip, forbidden) + remaining items in dbg / pure data / store / z_call;
    // other shapes (nested control flow) keep the container -> false (legacy gone).
    // Arm-tail br targets are the container itself, so dropping whole arm bodies is safe.
    // Straight-line scope blocks (void, no control flow, ending in a br back to themselves;
    // comptime-unrolled loop bodies and similar Sema wrappers) take the second rule below:
    // they are lexical scopes only, so their members splice into the surrounding flow as if
    // written inline, and the stations among them surface to the main scan. Any outside br
    // to such a block disqualifies it - the spliced members would gain a second,
    // unconditional entry.
    {
        var main_scan = main_pre.cursor();
        while (main_scan.next()) |body_member| {
            if (tags[@intFromEnum(body_member)] != .block) {
                try norm_body.append(gpa, body_member);
                continue;
            }
            const extra_idx = datas[@intFromEnum(body_member)].ty_pl.payload;
            const air_view = airViewOf(sema);
            const container_extra = air_view.extraData(Air.Block, extra_idx);
            const container_body = borrowBody(sema, container_extra.end, container_extra.data.body_len);
            // Safety guards carrying operand setup (see guardShapeOf): splice the setup into
            // the surrounding flow and shrink the guard to its branch, so the scan admits it
            // and the spill registration sees the setup's cross-segment reads.
            if (guardShapeOf(sema, body_member, true) and container_body.len > 1) {
                try spliceGuardLeadIn(sema_mut, gpa, &norm_body, body_member);
                continue;
            }
            // Pre-station necessity: inlining means something only with a directly-contained
            // z_call; otherwise follow the old single-layer skip (early-ret case).
            var has_zcall = false;
            var zcall_scan = container_body.cursor();
            while (zcall_scan.next()) |member| {
                if (tags[@intFromEnum(member)] == .@"z_call") {
                    has_zcall = true;
                    break;
                }
            }
            var shape_ok = has_zcall and container_body.len >= 2 and tags[@intFromEnum(container_body.at(container_body.len - 1))] == .cond_br;
            if (shape_ok) {
                var shape_scan = container_body.cursor();
                while (shape_scan.next()) |body_inst| {
                    const tag = tags[@intFromEnum(body_inst)];
                    const is_last_cond = tag == .cond_br and body_inst == container_body.at(container_body.len - 1);
                    // Only the last-item cond allowed; remaining items ban all control flow
                    // (including nested blocks).
                    if ((tag == .cond_br or tag == .br or tag == .ret or tag == .ret_safe or
                        tag == .loop or tag == .switch_br or tag == .block) and !is_last_cond) {
                        shape_ok = false;
                        break;
                    }
                    if (!compPureData(tag) and tag != .store and tag != .store_safe and
                        tag != .@"z_call" and tag != .cond_br and tag != .dbg_stmt and
                        tag != .dbg_empty_stmt) {
                        shape_ok = false;
                        break;
                    }
                }
            }
            if (!shape_ok) {
                // Straight-line scope block (see the rule description above): body
                // members stay subject to the same per-item admission as the main scan, so
                // no control flow slips past the shape gates, and the tail br must target
                // this very block.
                const scope_ok = blk: {
                    if (container_body.len == 0) break :blk false;
                    if (datas[@intFromEnum(body_member)].ty_pl.ty.toType().toIntern() != .void_type)
                        break :blk false;
                    const tail = container_body.at(container_body.len - 1);
                    if (tags[@intFromEnum(tail)] != .br) break :blk false;
                    if (datas[@intFromEnum(tail)].br.block_inst != body_member) break :blk false;
                    var member_scan = container_body.range(0, container_body.len - 1);
                    while (member_scan.next()) |member| {
                        const tag = tags[@intFromEnum(member)];
                        // Nested containers stay intact as members: splicing this scope
                        // surfaces them at top level, where the container recognizers
                        // (safety-assertion guards and the rest) already run. A container
                        // that the scan cannot place still rejects downstream, so the
                        // admission stays conservative.
                        if (tag == .block) continue;
                        if (compPureData(tag) or isDbgDecoration(tag) or tag == .store or
                            tag == .store_safe or tag == .@"z_call" or tag == .call or
                            tag == .call_never_tail or tag == .call_always_tail or
                            tag == .call_never_inline or tag == .dbg_var_ptr or
                            tag == .dbg_var_val or tag == .dbg_arg_inline) continue;
                        break :blk false;
                    }
                    const inst_count: u32 = @intCast(sema.air_instructions.len);
                    for (0..inst_count) |cursor| {
                        const other: Air.Inst.Index = @enumFromInt(cursor);
                        if (other == tail) continue;
                        if (tags[@intFromEnum(other)] != .br) continue;
                        if (datas[@intFromEnum(other)].br.block_inst == body_member) break :blk false;
                    }
                    break :blk true;
                };
                if (scope_ok) {
                    // Guards among the spliced members shrink to their branch, with their
                    // operand setup landing in the surrounding flow (see guardShapeOf).
                    const scope_len = container_body.len - 1;
                    var scope_idx: usize = 0;
                    while (scope_idx < scope_len) : (scope_idx += 1) {
                        const member = container_body.at(scope_idx);
                        if (tags[@intFromEnum(member)] == .block and
                            guardShapeOf(sema, member, true))
                        {
                            try spliceGuardLeadIn(sema_mut, gpa, &norm_body, member);
                            continue;
                        }
                        try norm_body.append(gpa, member);
                    }
                    continue;
                }
                try norm_body.append(gpa, body_member);
                continue;
            }
            try norm_body.appendSlice(gpa, container_body.get());
        }
        main_body = norm_body.items;
    }
    // Loop gate: top level = passthrough + single loop container + tail ret goes to loop
    // locating (read-only, zero mutation; other shapes -> null fall through to the legacy
    // path below, zero matrix risk). The gate precedes the main scan: loop-body markers
    // level, and the legacy scan rejects on sight (impure block -> false), so it must fork
    // first.
    // Loop pre-locating (read-only, zero AIR mutation; on hit the main scan skips
    // re-locating + admits top-level allocs. The legacy path's loop_site stays null
    // (non-loop shapes fail locating), untouched.) Diagnostics (graded locate success/failure:
    // chain's only absence means this cause; always runs after the arm gate, zero production
    // impact).
    if (loopSiteOf(sema, main_body)) |pre_loop_site| {
        survey.loop_site = pre_loop_site;
    } else {
    }
    // Switch container pre-locating (same mode as loop: read-only; on hit the main scan
    // skips the container. Naturally mutually exclusive with loop: wrap body = switch_br
    // not loop (loop locating nulls) / = loop not switch_br (switch locating nulls).
    if (try switchSiteOf(sema, main_body)) |pre_switch_site| {
        survey.switch_site = pre_switch_site;
    }
    // Straight-line var promotion collection: register every top-level alloc (isomorphic
    // with leaf/loop `plant var framing`: frame value slots + entry-derived slot pointers
    // + walker rewrites everything; void slots explicitly rejected). allocs enter only
    // the set, never segment members (the segment gate sees the post-rewrite world;
    // emission unchanged). Pure collection, zero mutation; the legacy path always rejects
    // top-level allocs (data gate), the set stays empty, untouched. The mutual-exclusion
    // gate comes later (at the expansion exclusion gate).
    // Register guard blocks (admitted on recognition; cond-collection exempted + consumed
    // by skipping in-segment-gate edges; emitted as-is with the segment flow).
    var guard_blocks: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer guard_blocks.deinit(gpa);
    for (main_body) |body_member| {
        if (tags[@intFromEnum(body_member)] != .alloc) continue;
        // Ownership partition: loop-path vars belong to loop (the locator already
        // registered them; the straight-line set excludes them - otherwise the exclusion
        // gate would wrongly kill loop shapes). Remaining top-level allocs are
        // straight-line candidates (other containers coexisting with straight lines are
        // rejected by the exclusion gate).
        if (survey.loop_site) |*loop_site| {
            var owned = false;
            for (loop_site.alloc_defs.items) |loop_alloc| if (loop_alloc == body_member) {
                owned = true;
                break;
            };
            if (owned) continue;
        }
        const alloc_ty: Type = datas[@intFromEnum(body_member)].ty.childType(sema.pt.zcu);
        if (alloc_ty.toIntern() == .void_type) return .rejected;
        try survey.straight_allocs.append(gpa, body_member);
        try survey.straight_tys.append(gpa, alloc_ty);
    }
    for (main_body) |inst| {
        // Per-instruction trace: the scan rejects at one of ~150 gates, and the bail line the
        // caller logs names only the survey. The last scanned instruction before it is the
        // offending one, which turns each rejection into a two-line read.
        log.debug("comp survey scan func={} inst={} tag={s}", .{
            @intFromEnum(func_index), @intFromEnum(inst), @tagName(tags[@intFromEnum(inst)]),
        });
        switch (tags[@intFromEnum(inst)]) {
            .arg => {
                seen += 1;
                if (seen == survey.user_count + 1) survey.task_arg = inst;
                if (seen == survey.user_count + 3) survey.result_arg = inst;
            },
            .save_err_return_trace_index, .dbg_stmt, .dbg_empty_stmt => {},
            // var/ptr/inline left for pass2 (attached with values, see below; skipped here
            // first).
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {},
            .@"z_task" => {
                // z_task = runtime-constant pointer derivation source (bitcast(task_arg)).
                // The def travels the flow as a member, rewritten in place at the rewrite
                // point: same-segment users read it directly, later-segment users take the
                // val-spill slots (ordinary member rules), and its own operand is the task
                // parameter (prologue-dominated, no slot needed). Early-exit chains
                // additionally re-derive it at their expansion head and remap their
                // references to that copy (see emitSegFlow), so the emitted member stays
                // dead for them. Record defs.
                try survey.z_task_defs.append(gpa, inst);
                try routeTopInst(
                    survey.sites.items.len, &survey.segments, &survey.pre_code, gpa, inst,
                );
            },
            .@"z_call" => {
                // Decode single sites immediately (shared helper with the catch-join
                // admission; miss -> reject, zero mutation).
                const site = try decodeStationSite(pt, sema_mut, inst) orelse return .rejected;
                try survey.sites.append(gpa, site);
                try survey.segments.append(gpa, .empty);
            },
            .ret, .ret_safe => {
                if (ret_inst != null) return .rejected;
                if (survey.ret_dispatch != null) return .rejected;
                ret_inst = inst;
            },
            else => {
                const inst_tag = tags[@intFromEnum(inst)];
                // Loop gate: locate top-level loop containers (single block wrapping a single
                // loop) first. The legacy scan always rejects here (impure block), so loop shapes
                // always arrive here; locate failure -> rejected downstream (loop other shapes:
                // whiletrue / multi-station / nested). Zero mutation: locating is read-only;
                // on success skip the container (markers live in arms, never enter sites).
                if (inst_tag == .block) {
                    // guard blocks (safety assertions: single cond + br-out arm + unreach cold
                    // arm; straight-line segment flow emits as-is, never entering cond
                    // collection - armless gates always reject, the legacy path rejects here).
                    // Pure recognition, zero mutation; non-guards fall to the legacy path below,
                    // untouched.
                    if (guardOf(sema, inst)) {
                        try guard_blocks.append(gpa, inst);
                        try routeTopInst(
                            survey.sites.items.len, &survey.segments,
                            &survey.pre_code, gpa, inst,
                            );
                        continue;
                    }
                    if (survey.loop_site) |*loop_site| {
                        if (inst == loop_site.wrap) continue;
                    } else if (loopSiteOf(sema, main_body)) |loop_site| {
                        if (inst == loop_site.wrap) {
                            survey.loop_site = loop_site;
                            continue;
                        }
                    }
                    // switch containers (skip on pre-locate hit; in-arm stations never enter
                    // sites).
                    if (survey.switch_site) |*switch_site| {
                        if (inst == switch_site.wrap) continue;
                    }
                }
                // Return-dispatch tail (see RetDispatch): a terminal bare cond matching the
                // dispatch shape is routed as the terminal delivery; every other bare cond
                // follows the old single-layer skip, untouched.
                if (inst_tag == .cond_br and inst == main_body[main_body.len - 1]) {
                    if (retDispatchOf(sema, &pt.zcu.intern_pool, inst, survey.result_ty)) |dispatch| {
                        if (survey.ret_dispatch != null or ret_inst != null) return .rejected;
                        survey.ret_dispatch = dispatch;
                        dispatch_ret = dispatch.likely_ret;
                        try routeTopInst(
                            survey.sites.items.len, &survey.segments, &survey.pre_code, gpa, inst,
                        );
                        continue;
                    }
                }
                if (inst_tag == .cond_br) continue;
                // Skip single-cond wrapper blocks (same predicate as the cond_owner
                // single-layer skip below: body holds exactly one cond_br; other-shape blocks
                // (multi-statement / non-cond) still rejected downstream. Zero mutation: skip
                // only, collect nothing.)
                if (inst_tag == .block) {
                    const extra_idx = datas[@intFromEnum(inst)].ty_pl.payload;
                    const air_view = airViewOf(sema);
                    const wrap_extra = air_view.extraData(Air.Block, extra_idx);
                    if (wrap_extra.data.body_len == 1) {
                        const wrap_body = borrowBody(sema, wrap_extra.end, wrap_extra.data.body_len);
                        if (tags[@intFromEnum(wrap_body.at(0))] == .cond_br) {
                            // Early-exit body blocks carrying then real code go through expansion
                            // recognition first (the old single-layer skip cannot carry divergent
                            // real-code arms, always rejected downstream; bare-ret shapes follow the
                            // old single-layer skip, untouched). Failed recognition still falls to
                            // the old single-layer skip (other shapes -> the existing downstream
                            // path).
                            if (thenHasBody(sema, wrap_body.at(0))) {
                                if (try earlyRetOf(sema_mut, inst, survey.z_task_defs.items)) |found_ret| {
                                    try survey.early_rets.append(gpa, found_ret);
                                    try routeTopInst(
                                        survey.sites.items.len, &survey.segments, &survey.pre_code, gpa, inst,
                                    );
                                    continue;
                                }
                            }
                            // Trace-restore sibling of a return-dispatch tail (see
                            // traceRestoreOf): rides the flow verbatim instead of taking
                            // the single-layer skip, so the trace write stays exact. The
                            // judged check must already sit in this segment (a cross-segment
                            // check read would need a slot of its own - fail loud).
                            if (traceRestoreOf(sema, inst)) {
                                const restore_body = borrowBody(
                                    sema, wrap_extra.end, wrap_extra.data.body_len,
                                );
                                const restore_cond = restore_body.at(0);
                                const restore_check = datas[@intFromEnum(restore_cond)].pl_op.operand
                                    .toIndexAllowNone() orelse return .rejected;
                                var check_here = false;
                                if (survey.sites.items.len == 0) {
                                    for (survey.pre_code.items) |member| if (member == restore_check) {
                                        check_here = true;
                                        break;
                                    };
                                } else {
                                    const cur_seg = survey.segments.items[
                                        survey.segments.items.len - 1
                                    ].items;
                                    for (cur_seg) |member| if (member == restore_check) {
                                        check_here = true;
                                        break;
                                    };
                                }
                                if (!check_here) return .rejected;
                                try routeTopInst(
                                    survey.sites.items.len, &survey.segments, &survey.pre_code, gpa, inst,
                                );
                                continue;
                            }
                            continue;
                        }
                    }
                    // early-exit: skip the single early block before the first station
                    // (post-gate single-layer skip cross-checks recognition; other shapes
                    // (post-station / multi-block / non-early) rejected downstream, zero
                    // mutation).
                    if (survey.sites.items.len == 0) {
                        if (earlyExitOf(sema_mut, inst, main_body, survey.user_count) != null) {
                            continue;
                        }
                    }
                    // Early-exit container expansion recognition (any segment: pre /
                    // post-station; old early-exit shapes (predicate arg-sourced) already
                    // recognized by the upstream prescan - this collects only what old
                    // recognition misses: chain length > 1 / non-arg predicate sources.
                    // Placeholders into the segment flow, expanded at emission (emitSegFlow).
                    if (try earlyRetOf(sema_mut, inst, survey.z_task_defs.items)) |found_ret| {
                        try survey.early_rets.append(gpa, found_ret);
                        try routeTopInst(
                            survey.sites.items.len, &survey.segments,
                            &survey.pre_code, gpa, inst,
                            );
                        continue;
                    }
                    // catch container recognition (bnd-try-yield: fallible call two-road
                    // convergence, no suspends, no stations). Placeholders into pre_code
                    // (pre-container station order kept; entry emits as-is - both arms of the
                    // in-block cond_br form their own LLVM BBs); container results across
                    // suspends reuse val/setup spill registration (block values like pre values):
                    // frame-slot access). Other shapes (handler bodies / nesting) rejected
                    // downstream, zero mutation.
                    if (catchOf(sema, inst)) {
                        try routeTopInst(
                            survey.sites.items.len, &survey.segments,
                            &survey.pre_code, gpa, inst,
                            );
                        continue;
                    }
                    // Catch-join containers over a station (see CatchJoin): decode the
                    // inner station as an ordinary site, then route the join container
                    // into the segment flow. Miss -> fall through, zero mutation.
                    if (try catchJoinStationOf(sema, inst)) |station| {
                        // Hoist the argument-computation prefix into the earlier segment
                        // (source order: everything the scan routed before this container).
                        // routeTopInst before the site append lands it in pre_code (first
                        // station) or the previous segment; the emission rewrite drops the
                        // container copies so the prefix evaluates exactly once.
                        const join_extra = airViewOf(sema).extraData(Air.Block, datas[@intFromEnum(inst)].ty_pl.payload);
                        const join_body = borrowBody(sema, join_extra.end, join_extra.data.body_len);
                        var join_scan = join_body.cursor();
                        while (join_scan.next()) |member| {
                            if (member == station) break;
                            const tag = tags[@intFromEnum(member)];
                            if (isDbgDecoration(tag) or tag == .save_err_return_trace_index) continue;
                            if (!catchJoinHoists(tag)) return .rejected;
                            try routeTopInst(
                                survey.sites.items.len, &survey.segments,
                                &survey.pre_code, gpa, member,
                                );
                        }
                        const site = try decodeStationSite(pt, sema_mut, station) orelse return .rejected;
                        try survey.sites.append(gpa, site);
                        try survey.segments.append(gpa, .empty);
                        try survey.catch_joins.append(gpa, .{ .container = inst, .station = station });
                        try routeTopInst(
                            survey.sites.items.len, &survey.segments,
                            &survey.pre_code, gpa, inst,
                            );
                        continue;
                    }
                    // Pure flow containers (if-expressions / if-statements: pure data, stores
                    // and calls, no markers or returns) ride the flow verbatim and keep their
                    // internal control flow; see pureFlowContainerOk for the escape rules.
                    if (try pureFlowContainerOk(sema, survey, inst)) {
                        try survey.pure_containers.append(gpa, inst);
                        try routeTopInst(
                            survey.sites.items.len, &survey.segments,
                            &survey.pre_code, gpa, inst,
                            );
                        continue;
                    }
                }
                // Nested early-return containers (fallible-call road: a `.@"try"` whose body is
                // the error arm and ends in a ret). Admitted verbatim as a flow member, the
                // nested ret is delivered at emission (rewriteNestedExit); placed outside the
                // `.block` chain because the container is not a block. Skipped in the one shape
                // whose result slot the prologue does not pre-synthesize (arms present, no
                // post-station site - same predicate as the prologue; other shapes reject
                // downstream, zero mutation).
                if (inst_tag == .@"try" and
                    (survey.arm_sites.items.len == 0 or survey.sites.items.len > 0))
                {
                    if (nestedExitOf(sema, inst)) |found_exit| {
                        try survey.nested_exits.append(gpa, found_exit);
                        try routeTopInst(
                            survey.sites.items.len, &survey.segments,
                            &survey.pre_code, gpa, inst,
                            );
                        continue;
                    }
                }
                // Segmented pure instructions + segmented local stores (except atomic stores)
                // + ordinary in-segment calls. 4e once rejected `.call` (the old re-run model:
                // the same def killed on both the first-entry road and the R road). Post-
                // deliveness, post-segment code emits physically once per segment (segments[k]
                // lands in the else_k arm as-is; pre lands in the entry first-entry zone), call
                // defs single-defined single-killed; cross-segment uses / args are taken over
                // by val-spill frame slots (RefWalker already covers call extra), LLVM true
                // dominance holds naturally - isomorphic with C/C++ computed goto, no
                // per-chain cloning needed. Control flow / alloc etc. -> other shapes.
                // Top-level direct cond_br containers (single cond + dual-arm termination +
                // single in-arm z_call, other shapes -> sink/join) handled by the arm collector;
                // skipped here (post-gate survey cross-checks, zero mutation). Loop containers
                // already recognized upstream (success means continue); blocks reaching here
                // are all other shapes. Loop-shape top-level alloc/store enter pre_code (dead
                // replay after var-framing rewrite; stores are always var-alloc sourced (the
                // leading gate already guarantees it), the rewrite walker swaps all operands
                // fresh with no orphans; dbg_var_ptr attachments unbroken, pass2 gate). The
                // legacy path's loop_site stays null (pre-locating failed); alloc/store still
                // rejected downstream, untouched.
                if (survey.loop_site != null and (inst_tag == .alloc or inst_tag == .store or
                    inst_tag == .store_safe)) {
                    if (inst_tag != .alloc) {
                        const store_bin = datas[@intFromEnum(inst)].bin_op;
                        const dest_idx = store_bin.lhs.toIndex() orelse return .rejected;
                        var dest_is_loop_alloc = false;
                        if (survey.loop_site) |*loop_site|
                            for (loop_site.alloc_defs.items) |alloc_def|
                            if (alloc_def == dest_idx) {
                            dest_is_loop_alloc = true;
                            break;
                        };
                        if (!dest_is_loop_alloc) return .rejected;
                    }
                    try survey.pre_code.append(gpa, inst);
                    continue;
                }
                // Straight-line var promotion admit (isomorphic with loop arms,
                // loop_site-independent: allocs only register (into the upper set, never
                // segments); store(_safe) requires dest in the set (post-rewrite dest = slot
                // pointer, emitted inside the segment); non-set stores fall to the legacy path
                // below (store exemption lives in the data gate); dbg family always skipped by
                // the main scan (above), pass2 attaches by the set. The legacy path still rejects
                // top-level allocs / outward stores downstream, untouched).
                if (inst_tag == .alloc) {
                    var known = false;
                    for (survey.straight_allocs.items) |straight_alloc| if (straight_alloc == inst) {
                        known = true;
                        break;
                    };
                    if (known) continue;
                }
                if (inst_tag == .store or inst_tag == .store_safe) {
                    const store_bin = datas[@intFromEnum(inst)].bin_op;
                    var is_vstore = false;
                    if (store_bin.lhs.toIndexAllowNone()) |dest_idx| {
                        for (survey.straight_allocs.items) |straight_alloc| if (straight_alloc == dest_idx) {
                            is_vstore = true;
                            break;
                        };
                    }
                    if (is_vstore) {
                        try routeTopInst(
                            survey.sites.items.len, &survey.segments,
                            &survey.pre_code, gpa, inst,
                            );
                        continue;
                    }
                }
                // Pure projection family (slice/aggregate derivation: no side effects, no
                // control, same class as bitcast). surgical: open only the main-scan gate
                // (in-segment direct links), compPureData untouched (D pure-shape clone gate
                // untouched).
                if (!compRematOk(inst_tag)) return .rejected;
                // switch: post-container tail code (dbg/load) not collected - lowerCompSwitch
                // emits tail code uniformly (post-block semantics); collecting would mis-emit
                // Val-spill pre stores (use-before-def, zassert proves it).
                if (survey.switch_site == null) {
                    try routeTopInst(survey.sites.items.len, &survey.segments, &survey.pre_code, gpa, inst);
                }
            },
        }
    }
    // Collect in-arm sites (survey body-tree locating; top-level direct single cond +
    // dual-arm termination + single in-arm z_call; other shapes -> false, zero mutation.
    // Post-gate survey cross-check + emission, see below.)
    var cfg_survey = CfgSurvey{};
    defer cfg_survey.deinit(gpa);
    try cfg_survey.run(sema, func_index, main_body);
    // Top-level cond containers unique (blocking criterion: dual cond / cond + top-level
    // station -> other shapes). Single-layer skip: Sema often wraps ifs as
    // block{cond_br{...}}; the cond is not top-level-direct but a direct child of the
    // block. The gate skips through single-layer blocks to find the unique cond: pure
    // skip (top-level-direct cond vs single-block-wrapped cond, pick one; dual cond /
    // dual block / multi-statement inside block -> other shapes). Emission still splices
    // cond in place (container untouched, values travel the frame).
    var cond_owner: ?Air.Inst.Index = null;
    var cond_wrap: ?Air.Inst.Index = null; // Outer block when seen through a single layer
    // (null for the direct shape)
    // First-station single early block (entry evaluates,
    // assembly recognizes)
    var seen_top_site = false; // early must precede the first top-level z_call (scan-order
    // position criterion)
    for (main_body) |inst| {
        const inst_tag = tags[@intFromEnum(inst)];
        log.debug("comp survey tail func={} inst={} tag={s}", .{
            @intFromEnum(func_index), @intFromEnum(inst), @tagName(inst_tag),
        });
        if (inst_tag == .@"z_call") seen_top_site = true;
        if (inst_tag == .cond_br) {
            // Return-dispatch tail (see RetDispatch): terminal delivery, not an arm shape.
            if (survey.ret_dispatch) |dispatch| {
                if (dispatch.cond == inst) continue;
            }
            if (cond_owner != null) return .rejected;
            cond_owner = inst;
            continue;
        }
        if (inst_tag != .block) continue;
        // guard blocks stay out of cond_owner (cond emits as-is with the segment flow;
        // single/multi-statement branches equally exempted, guards always hold a single
        // cond, skip recognition directly).
        if (guardOf(sema, inst)) continue;
        // Loop containers skipped (skeleton kept in place, survey doesn't recognize; the
        // legacy path's loop_site stays null, untouched).
        if (survey.loop_site) |*loop_site| if (inst == loop_site.wrap) continue;
        // Switch containers skipped (skeleton kept in place; arm sites stay out of
        // cond/arm collection).
        if (survey.switch_site) |*switch_site| if (inst == switch_site.wrap) continue;
        // Single-layer skip: the block body must hold exactly one cond_br; multi-statement
        // blocks try early-exit first (single pre-first-station block; post-station /
        // multi-block / non-early -> false as before, zero mutation).
        // Pure flow containers ride the flow verbatim (already routed by the main scan):
        // their conditional is internal flow, not an arm shape. Checked before the body
        // length split: a single-member container (pure constants in both arms) is still
        // that container, not an arm shape.
        var is_pure_container = false;
        for (survey.pure_containers.items) |pure_container| if (pure_container == inst) {
            is_pure_container = true;
            break;
        };
        if (is_pure_container) continue;
        // Catch-join containers ride the segment flow verbatim (routed by the main
        // scan): their conditional is internal flow, not an arm shape.
        var is_catch_join = false;
        for (survey.catch_joins.items) |join| if (join.container == inst) {
            is_catch_join = true;
            break;
        };
        if (is_catch_join) continue;
        // Trace-restore sibling of a return-dispatch tail (see traceRestoreOf): routed
        // verbatim by the main scan, its conditional is internal flow, not an arm shape.
        if (traceRestoreOf(sema, inst)) continue;
        const block_payload = datas[@intFromEnum(inst)].ty_pl.payload;
        const air_view = airViewOf(sema);
        const block_extra = air_view.extraData(Air.Block, block_payload);
        if (block_extra.data.body_len != 1) {
            // Early-exit containers (expansion-table hits) stay out of cond_owner (cond emits
            // with the segment-flow expansion).
            var is_early_ret = false;
            for (survey.early_rets.items) |*early_ret| if (early_ret.block == inst) {
                is_early_ret = true;
                break;
            };
            if (is_early_ret) continue;
            // catch containers (fallible two-road convergence, recognized as in the main
            // scan) stay out of cond collection (cond emits as-is with the skeleton inside
            // the container; post-station positions admitted too - no early after catch
            // stations).
            if (catchOf(sema, inst)) continue;
            if (seen_top_site or survey.early_exit != null) return .rejected;
            survey.early_exit =
                earlyExitOf(sema_mut, inst, main_body, survey.user_count) orelse return .rejected;
            continue;
        }
        const scan_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
        // the segment flow; multi-statement blocks exempted in the upper branch (is_er),
        // single-statement blocks filled in here - otherwise the exclusion gate would
        // wrongly kill).
        var is_early_ret = false;
        for (survey.early_rets.items) |*early_ret| if (early_ret.block == inst) {
            is_early_ret = true;
            break;
        };
        if (is_early_ret) continue;
        if (tags[@intFromEnum(scan_body.at(0))] != .cond_br) return .rejected;
        if (cond_owner != null) return .rejected;
        cond_owner = scan_body.at(0);
        cond_wrap = inst;
    }
    // Reachable-body-member set (gate scans filter orphan references; shared by all
    // full-flat gates after building).
    var reach_set: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer reach_set.deinit(gpa);
    try reachableSet(sema, main_body, &reach_set);
    // Expansion exclusion gate (zero mutation): early-exit containers take only flat
    // straight-line shapes (expanded inside the emission segment flow); arm shapes
    // (cond_owner) / loop shapes (loop_site) coexisting -> other shapes explicitly
    // rejected.
    if (survey.early_rets.items.len > 0 and cond_owner != null) return .rejected;
    // Straight-line var promotion exclusion gate (zero mutation): only flat straight-line
    // assembly knows straight slots; arm shapes (cond_owner/arm) / loop shapes (loop_site)
    // / switch shapes coexisting -> other shapes explicitly rejected (those assemblies
    // don't know straight slots; missing rewrites mean dangling). The verdict is deferred
    // past the arm collection: the load-tail delivery leaves its local write-only (the
    // ref walk there proves it has no reader), so that alloc needs no slot at all.
    const straight_alloc_shape = survey.straight_allocs.items.len > 0 and (cond_owner != null or
        survey.arm_sites.items.len != 0 or survey.loop_site != null or
            survey.switch_site != null);
    // z_task user gate (zero mutation): users are dbg, early-exit chain members (the chain
    // expansion re-derives + remaps, see inEarlyRetChain) or flow members (the def travels
    // the flow: same-segment reads link directly, later-segment reads take the val-spill
    // slots). Anything else (other containers' internals) -> other shapes.
    for (survey.z_task_defs.items) |z_task_def| {
        var walker = FindWalker{ .sema = sema };
        const inst_count: u32 = @intCast(sema.air_instructions.len);
        for (0..inst_count) |cursor| {
            const user: Air.Inst.Index = @enumFromInt(cursor);
            if (user == z_task_def) continue;
            if (!reach_set.contains(user)) continue;
            const outcome = try walker.visit(user, .{ .find = z_task_def });
            if (!outcome.ok) return .rejected;
            if (!outcome.found) continue;
            switch (tags[@intFromEnum(user)]) {
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                else => {
                    if (inEarlyRetChain(sema, survey, user)) continue;
                    var in_flow = false;
                    for (survey.pre_code.items) |flow_member| if (flow_member == user) {
                        in_flow = true;
                        break;
                    };
                    if (!in_flow) for (survey.segments.items) |segment| {
                        for (segment.items) |flow_member| if (flow_member == user) {
                            in_flow = true;
                            break;
                        };
                        if (in_flow) break;
                    };
                    if (!in_flow) return .rejected;
                },
            }
        }
    }
    if (cond_owner) |owner| {
        // Join shape: top-level stations = tail stations, coexisting
        // with cond admitted (cross-check gate after; zero mutation). Arm snapshots
        // (zero appends at survey time, borrowing stable; read-only then/else arms).
        const cond_extra = blk: {
            const cond_air = airViewOf(sema);
            break :blk cond_air.extraData(Air.CondBr, datas[@intFromEnum(owner)].pl_op.payload);
        };
        const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
        const else_body = borrowBody(
            sema,
            cond_extra.end + cond_extra.data.then_body_len,
            cond_extra.data.else_body_len,
        );
        // Both arms must terminate explicitly (terminator closure: br/ret family; fall-off
        // arms -> other shapes).
        for ([2]BodyRef{ then_body, else_body }) |arm| {
            if (arm.len == 0) return .rejected;
            const last_tag = tags[@intFromEnum(arm.at(arm.len - 1))];
            if (last_tag != .br and last_tag != .ret and last_tag != .ret_safe) return .rejected;
        }
        // Collect single z_call per arm (in-arm other shapes: multi marker / control flow /
        // call / alloc -> other shapes).
        var arm_idx: u32 = 0;
        for ([2]BodyRef{ then_body, else_body }) |arm| {
            var found: ?usize = null;
            var site_scan = arm.cursor();
            while (site_scan.next()) |member| {
                if (tags[@intFromEnum(member)] == .@"z_call") {
                    if (found != null) return .rejected;
                    found = site_scan.pos - 1;
                }
            }
            // Site-less arm: the only admitted shape is decoration plus a single branch
            // back out of the container. That is the road that skips the station and
            // carries on with the container tail. Its body is never emitted - the assembly
            // gives it a section that delivers the tail ret value - so admission has to see
            // that it holds no effectful work.
            const pos = found orelse {
                const wrap_idx = cond_wrap orelse return .rejected;
                var skip_scan = arm.cursor();
                while (skip_scan.next()) |member| {
                    const tag = tags[@intFromEnum(member)];
                    if (isAnyDbgDecoration(tag)) continue;
                    if (tag != .br) return .rejected;
                    if (datas[@intFromEnum(member)].br.block_inst != wrap_idx) return .rejected;
                }
                continue;
            };
            const marker = arm.at(pos);
            // Decode markers immediately (owned copied first, isomorphic with top-level
            // stations; failure -> false, zero mutation).
            const child_r_ty: Type = datas[@intFromEnum(marker)].ty_pl.ty.toType();
            const marker_payload = datas[@intFromEnum(marker)].ty_pl.payload;
            const inner_idx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[marker_payload + 1]);
            if (tags[@intFromEnum(inner_idx)] != .call) return .rejected;
            const call_op = datas[@intFromEnum(inner_idx)].pl_op;
            const call_payload = call_op.payload;
            const extra_idx: usize = @intCast(sema.air_extra.items[call_payload]);
            if (extra_idx < z_hidden_param_count) return .rejected;
            const call_arg_refs: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[call_payload + 1 ..][0..extra_idx]);
            const site_users: []const Air.Inst.Ref = call_arg_refs[0 .. extra_idx - z_hidden_param_count];
            const callee_ref = call_op.operand;
            const callee_value = (sema_mut.resolveValue(callee_ref) catch return .rejected) orelse return .rejected;
            const interned_index = callee_value.toIntern();
            if (ip.indexToKey(interned_index) != .func) return .rejected;
            const callee_ty = Type.fromInterned(ip.indexToKey(interned_index).func.ty);
            const callee_info = zcu.typeToFunc(callee_ty) orelse return .rejected;
            if (callee_info.comptime_bits != 0) return .rejected;
            if (callee_info.param_types.len < z_hidden_param_count) return .rejected;
            if (site_users.len != callee_info.param_types.len - z_hidden_param_count) return .rejected;
            var arm_site = ZArmSite{
                .owner = owner, .then_arm = arm_idx == 0, .marker = marker,
                .inner = inner_idx, .callee_ref = callee_ref, .callee_func_idx = interned_index, .args = .empty,
                .ptypes = .empty, .child_ty = undefined, .child_r_ty = child_r_ty,
                .delivers = false,
            };
            errdefer {
                arm_site.args.deinit(gpa);
                arm_site.ptypes.deinit(gpa);
            }
            try arm_site.args.appendSlice(gpa, site_users);
            try arm_site.ptypes.appendSlice(gpa, callee_info.param_types.get(ip)[0..callee_info.param_types.len]);
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                if (zcu.z_expand_active.contains(interned_index)) return .rejected;
                zcu.z_expand_active.put(gpa, interned_index, {}) catch return .rejected;
                zcu.comp.mutex.unlock();
                defer zcu.comp.mutex.lock();
                pt.ensureFuncBodyUpToDate(interned_index) catch return .rejected;
                _ = zcu.z_expand_active.swapRemove(interned_index);
            }
            arm_site.child_ty = blk: {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                const owner_nav = ip.indexToKey(interned_index).func.owner_nav;
                if (zcu.frame_ty_of.get(interned_index)) |owner_frame_ty| break :blk Type.fromInterned(owner_frame_ty);
                if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(owner_nav)))) |owner_frame_ty|
                    break :blk Type.fromInterned(owner_frame_ty);
                return .rejected;
            };
            // Two arm tails are admitted. The void shape ends the arm right after the
            // marker with the container branch: the station value is dropped and the tail
            // value (a constant) is delivered at the arm road end. The delivery shape ends
            // the arm with a ret whose operand is the marker itself - the arm returns the
            // station result, so the child writes straight into the function result
            // location and the constant store is skipped for that arm. Admission has to
            // hold the delivery invariant (the child result feeds the result location
            // unchanged), hence the type equality below. Everything else is other shapes.
            var delivers = false;
            var delivery_slot: ?Air.Inst.Index = null;
            var delivery_store_pos: ?usize = null;
            var pure_scan = arm.cursor();
            while (pure_scan.next()) |member| {
                const k = pure_scan.pos - 1;
                if (k == pos) continue;
                const tag = tags[@intFromEnum(member)];
                if (tag == .ret or tag == .ret_safe) {
                    if (k != arm.len - 1) return .rejected; // Delivery closes the arm
                    if (delivers) return .rejected;
                    if (dataOf(sema, member).un_op.toIndexAllowNone() != marker) return .rejected;
                    delivers = true;
                    continue;
                }
                if (tag == .store or tag == .store_safe) {
                    // Store delivery: the arm stores the station result into a local and
                    // the container tail returns that local. The tail gate holds the
                    // invariant (that local has no other reader, every arm writes the
                    // same one), so the store itself never runs.
                    if (k != pos + 1 or delivers) return .rejected;
                    if (dataOf(sema, member).bin_op.rhs.toIndexAllowNone() != marker) return .rejected;
                    if (dataOf(sema, member).bin_op.lhs.toIndexAllowNone()) |slot_idx| {
                        delivery_slot = slot_idx;
                    } else return .rejected;
                    delivers = true;
                    delivery_store_pos = k;
                    continue;
                }
                if (tag == .br) {
                    if (k != pos + 1 and (delivery_store_pos == null or k != delivery_store_pos.? + 1))
                        return .rejected;
                    continue;
                }
                if (k > pos) {
                    if (!isAnyDbgDecoration(tag)) return .rejected;
                    continue;
                }
                if (!isDbgDecoration(tag)) return .rejected;
            }
            if (child_r_ty.toIntern() != .void_type) {
                if (!delivers) return .rejected; // Non-void without a delivery -> sink/join shapes
                if (child_r_ty.toIntern() != survey.result_ty.toIntern()) return .rejected;
            }
            log.debug("comp survey arm-site delivers={d} slot={d}", .{
                @intFromBool(delivers),
                if (delivery_slot) |slot_idx| @as(i64, @intFromEnum(slot_idx)) else @as(i64, -1),
            });
            // Station args must be prologue-dominated (.arg / constants used directly;
            // segment values / non-void markers -> sink/join). Constants = toIndex null
            // (literals inlined into extra, no inst); .arg = prologue-dominated. void
            // markers carry no value (dropped at emission); non-void marker values across
            // suspends -> sink/join.
            for (arm_site.args.items) |setup_arg| {
                const setup_arg_idx = setup_arg.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(setup_arg_idx)] == .arg) continue;
                var is_arm_marker = false;
                for (survey.arm_sites.items) |prev| {
                    if (prev.marker == setup_arg_idx) {
                        is_arm_marker = true;
                        break;
                    }
                }
                if (is_arm_marker) return .rejected;
                for (survey.sites.items) |site| {
                    if (site.marker == setup_arg_idx) return .rejected;
                }
                // Segment values that are neither .arg nor markers (pre / in-arm defs) ->
                // sink/join (in-arm re-drives don't dominate).
                return .rejected;
            }
            arm_site.delivers = delivers;
            arm_site.delivery_slot = delivery_slot;
            try survey.arm_sites.append(gpa, arm_site);
            arm_idx += 1;
        }
        if (survey.arm_sites.items.len == 0) return .rejected;
    }
    // Loop gate (top-level sites/arms both empty + loop_site hits take the loop branch;
    // other shapes already rejected upstream). Mutual exclusion: either of sites/arms
    // non-empty -> loop_site always null (the locator nulls on top-level z_call/cond;
    // structurally mutually exclusive; asserted explicitly here again, belt and
    // suspenders). Decode loop markers (owned copied first, isomorphic with sites;
    // failure -> false, zero mutation).
    if (survey.loop_site) |*loop_site| {
        if (survey.sites.items.len != 0 or survey.arm_sites.items.len != 0) return .rejected;
        // Early-exit containers and loop shapes are mutually exclusive (the loop emission
        // path has no expansion; other shapes).
        if (survey.early_rets.items.len > 0) return .rejected;
        const call_op = datas[@intFromEnum(loop_site.inner)].pl_op;
        const call_payload = call_op.payload;
        const extra_idx: usize = @intCast(sema.air_extra.items[call_payload]);
        if (extra_idx < z_hidden_param_count) return .rejected;
        const call_arg_refs: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[call_payload + 1 ..][0..extra_idx]);
        const site_users: []const Air.Inst.Ref = call_arg_refs[0 .. extra_idx - z_hidden_param_count];
        const callee_ref = call_op.operand;
        const callee_value = (sema_mut.resolveValue(callee_ref) catch return .rejected) orelse return .rejected;
        const interned_index = callee_value.toIntern();
        if (ip.indexToKey(interned_index) != .func) return .rejected;
        const callee_ty = Type.fromInterned(ip.indexToKey(interned_index).func.ty);
        const callee_info = zcu.typeToFunc(callee_ty) orelse return .rejected;
        if (callee_info.comptime_bits != 0) return .rejected;
        if (callee_info.param_types.len < z_hidden_param_count) return .rejected;
        if (site_users.len != callee_info.param_types.len - z_hidden_param_count) return .rejected;
        try loop_site.args.appendSlice(gpa, site_users);
        try loop_site.ptypes.appendSlice(gpa, callee_info.param_types.get(ip)[0..callee_info.param_types.len]);
        loop_site.callee_ref = callee_ref;
        loop_site.callee_func_idx = interned_index;
        {
            zcu.comp.mutex.lock();
            defer zcu.comp.mutex.unlock();
            if (zcu.z_expand_active.contains(interned_index)) return .rejected;
            zcu.z_expand_active.put(gpa, interned_index, {}) catch return .rejected;
            zcu.comp.mutex.unlock();
            defer zcu.comp.mutex.lock();
            pt.ensureFuncBodyUpToDate(interned_index) catch return .rejected;
            _ = zcu.z_expand_active.swapRemove(interned_index);
        }
        loop_site.child_ty = blk: {
            zcu.comp.mutex.lock();
            defer zcu.comp.mutex.unlock();
            const owner_nav = ip.indexToKey(interned_index).func.owner_nav;
            if (zcu.frame_ty_of.get(interned_index)) |owner_frame_ty| break :blk Type.fromInterned(owner_frame_ty);
            if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(owner_nav)))) |owner_frame_ty|
                break :blk Type.fromInterned(owner_frame_ty);
            return .rejected;
        };
        // Pillar: void children (non-void child value flows are other shapes, zero
        // mutation).
        if (loop_site.child_r_ty.toIntern() != .void_type) return .rejected;
        // Fill in the cond-bit consumer station (cond_site: inner decodes callee/args/
        // child_ty live, isomorphic with body stations; value flow = bool feeds the cond
        // bit directly - cond_child_r_ty non-void (assembly loads back to read); child
        // frames tolerate hetero-types (child slot max union, alignment checked in the
        // assembly zone); args prologue-dominated).
        if (loop_site.cond_site) {
            if (loop_site.cond_child_r_ty.toIntern() == .void_type) return .rejected;
            const cond_call_op = datas[@intFromEnum(loop_site.cond_inner)].pl_op;
            const cond_call_payload = cond_call_op.payload;
            const cond_arg_count: usize = @intCast(sema.air_extra.items[cond_call_payload]);
            if (cond_arg_count < z_hidden_param_count) return .rejected;
            const cond_call_args: []const Air.Inst.Ref =
                @ptrCast(sema.air_extra.items[cond_call_payload + 1 ..][0..cond_arg_count]);
            const cond_user_args: []const Air.Inst.Ref = cond_call_args[0 .. cond_arg_count - z_hidden_param_count];
            const cond_callee_ref = cond_call_op.operand;
            const cond_callee_value = (sema_mut.resolveValue(cond_callee_ref) catch return .rejected) orelse return .rejected;
            const cond_callee_index = cond_callee_value.toIntern();
            if (ip.indexToKey(cond_callee_index) != .func) return .rejected;
            const cond_callee_ty = Type.fromInterned(ip.indexToKey(cond_callee_index).func.ty);
            const cond_callee_info = zcu.typeToFunc(cond_callee_ty) orelse return .rejected;
            if (cond_callee_info.comptime_bits != 0) return .rejected;
            if (cond_callee_info.param_types.len < z_hidden_param_count) return .rejected;
            if (cond_user_args.len != cond_callee_info.param_types.len - z_hidden_param_count) return .rejected;
            try loop_site.cond_args.appendSlice(gpa, cond_user_args);
            try loop_site.cond_ptypes.appendSlice(gpa, cond_callee_info.param_types.get(ip)[0..cond_callee_info.param_types.len]);
            loop_site.cond_callee_ref = cond_callee_ref;
            loop_site.cond_callee_func_idx = cond_callee_index;
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                if (zcu.z_expand_active.contains(cond_callee_index)) return .rejected;
                zcu.z_expand_active.put(gpa, cond_callee_index, {}) catch return .rejected;
                zcu.comp.mutex.unlock();
                defer zcu.comp.mutex.lock();
                pt.ensureFuncBodyUpToDate(cond_callee_index) catch return .rejected;
                _ = zcu.z_expand_active.swapRemove(cond_callee_index);
            }
            loop_site.cond_child_ty = blk: {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                const cond_owner_nav = ip.indexToKey(cond_callee_index).func.owner_nav;
                if (zcu.frame_ty_of.get(cond_callee_index)) |owner_frame_ty| break :blk Type.fromInterned(owner_frame_ty);
                if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(cond_owner_nav)))) |owner_frame_ty|
                    break :blk Type.fromInterned(owner_frame_ty);
                return .rejected;
            };
            for (loop_site.cond_args.items) |setup_arg| {
                const setup_arg_idx = setup_arg.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(setup_arg_idx)] == .arg) continue;
                return .rejected;
            }
        }
        // Pillar: suspend-arm-body discipline (front-loaded version isomorphic with leaf
        // nested splice - the gate section cross-checks read-only, zero mutation; assembly
        // reuses the same snapshot, no re-locating drift). Remaining in-arm items in dbg /
        // pure data / load / store / br (outside cond evaluation + i+=1 tail + back-jump;
        // call -> another round). Markers sit right before the terminating br (no
        // post-segment beyond post-segments - post-segments are arm-tail code, splice
        // dual-placement split). Args must be prologue-dominated (.arg / constants used
        // directly; segment values / markers -> another round, in-arm re-drives don't
        // dominate). The body shape (body_line) takes the body gate (branch below); both
        // shapes share the arg-dominance gate (at the end).
        if (loop_site.body_line) {
            // Body snapshot consistency (write-back target loop payload fetched live)
            // + body discipline belt-and-suspenders re-check (the locator already verified
            // everything; this only guards against append-era drift: structural positions +
            // banned items).
            const block_view = airViewOf(sema);
            const block_extra = block_view.extraData(Air.Block, datas[@intFromEnum(loop_site.loop_body)].ty_pl.payload);
            const loop_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
            if (loop_body.len != loop_site.arm_len) return .rejected;
            if (loop_body.at(loop_site.marker_pos) != loop_site.marker) return .rejected;
            if (tags[@intFromEnum(loop_body.at(loop_body.len - 1))] != .repeat) return .rejected;
            var snap_scan = loop_body.cursor();
            while (snap_scan.next()) |member| {
                const k = snap_scan.pos - 1;
                if (k == loop_site.marker_pos) continue;
                const tag = tags[@intFromEnum(member)];
                if (k < loop_site.marker_pos) {
                    if (isDbgDecoration(tag)) continue;
                    if (tag == .block) continue; // Leading early-exit block (the locator
                    // already verified single-cond early exit)
                    return .rejected;
                }
                if (k == loop_body.len - 1) {
                    if (tag != .repeat) return .rejected;
                    continue;
                }
                switch (tag) {
                    .call, .br, .cond_br, .block, .loop => return .rejected,
                    else => {},
                }
            }
        } else {
            const view = airViewOf(sema);
            const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(loop_site.cond)].pl_op.payload);
            const arm: BodyRef = if (loop_site.then_arm)
                borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len)
            else
                borrowBody(
                    sema,
                    cond_extra.end + cond_extra.data.then_body_len,
                    cond_extra.data.else_body_len,
                );
            if (arm.len != loop_site.arm_len) return .rejected;
            if (arm.at(loop_site.marker_pos) != loop_site.marker) return .rejected;
            // Resume-road crossings first (head defs used past the marker take frame
            // slots; the discipline loop and the arg gate below admit crossing refs
            // because the rewrite swaps them to reloads).
            if (!try loopArmCrossingsOk(sema, arm.get(), loop_site)) return .rejected;
            var arm_scan = arm.cursor();
            while (arm_scan.next()) |member| {
                const k = arm_scan.pos - 1;
                if (k == loop_site.marker_pos) continue;
                const tag = tags[@intFromEnum(member)];
                if (tag == .br) {
                    if (k != loop_site.marker_pos + 1 and k != arm.len - 1) return .rejected;
                    continue;
                }
                if (k > loop_site.marker_pos and k != arm.len - 1 and k != arm.len - 2) {
                    // Nested if-blocks travel whole into the arm tail (single-level
                    // control + resume-road-safe operands per the helper; anything
                    // beyond that stays rejected for crossing-spill work).
                    if (tag == .block) {
                        if (!try loopArmNestedBlockOk(sema, member, arm.get(), k, loop_site)) return .rejected;
                        continue;
                    }
                    if (!loopArmDataOk(tag) and tag != .store and tag != .store_safe)
                        return .rejected;
                } else if (k < loop_site.marker_pos) {
                    // Head admits pure derivations (loads feeding the marker), the
                    // optional capture payload (safety-checked at its head position;
                    // never repositioned, only spilled), plus decoration. Crossing
                    // computation above spills any post-marker use, the rest stays
                    // head-local.
                    if (!loopArmDataOk(tag) and tag != .optional_payload and
                        tag != .dbg_var_ptr and tag != .dbg_var_val and tag != .dbg_arg_inline)
                        return .rejected;
                }
            }
        }
        // Shared by both shapes: args must be prologue-dominated (.arg / constants /
        // crossing reloads at the call site; segment values / markers -> another round).
        for (loop_site.args.items) |setup_arg| {
            const setup_arg_idx = setup_arg.toIndexAllowNone() orelse continue;
            if (tags[@intFromEnum(setup_arg_idx)] == .arg) continue;
            var is_crossing = false;
            for (loop_site.cross_defs.items) |cross_def| if (cross_def == setup_arg_idx) {
                is_crossing = true;
                break;
            };
            if (is_crossing) continue;
            return .rejected;
        }
    }
    // Switch container gate (arm-site decode + discipline; isomorphic with the loop
    // gate. Mutual exclusion: sites/arm/loop/early_rets all empty (the read-only locator
    // already guarantees structural exclusion; asserted explicitly here, belt and
    // suspenders). Routing values (switch operand) prologue-dominated (.arg / constants -
    // fixed before the first drive, steady-state after resume goes straight past into arm
    // R). Arm discipline: the locator already verified (dbg + single z_call + tail br out
    // of container); decode + arg gate here.
    if (survey.switch_site) |*switch_site| {
        if (survey.sites.items.len != 0 or survey.arm_sites.items.len != 0 or
            survey.loop_site != null) return .rejected;
        if (survey.early_rets.items.len > 0) return .rejected;
        if (ret_inst == null) return .rejected;
        const switch_op = dataOf(sema, switch_site.switch_inst).pl_op.operand;
        if (switch_op.toIndexAllowNone()) |switch_operand_idx| {
            if (tags[@intFromEnum(switch_operand_idx)] != .arg) return .rejected;
        }
        for (switch_site.arms.items) |*arm| {
            // Pillar: void children (non-void arm value flows are other shapes, zero
            // mutation).
            if (arm.child_r_ty.toIntern() != .void_type) return .rejected;
            const arm_call_op = datas[@intFromEnum(arm.inner)].pl_op;
            const arm_call_payload = arm_call_op.payload;
            const arm_arg_count: usize = @intCast(sema.air_extra.items[arm_call_payload]);
            if (arm_arg_count < z_hidden_param_count) return .rejected;
            const arm_call_args: []const Air.Inst.Ref =
                @ptrCast(sema.air_extra.items[arm_call_payload + 1 ..][0..arm_arg_count]);
            const arm_user_args: []const Air.Inst.Ref = arm_call_args[0 .. arm_arg_count - z_hidden_param_count];
            const arm_callee_ref = arm_call_op.operand;
            const arm_callee_value = (sema_mut.resolveValue(arm_callee_ref) catch return .rejected) orelse return .rejected;
            const switch_callee_index = arm_callee_value.toIntern();
            if (ip.indexToKey(switch_callee_index) != .func) return .rejected;
            const arm_callee_ty = Type.fromInterned(ip.indexToKey(switch_callee_index).func.ty);
            const arm_callee_info = zcu.typeToFunc(arm_callee_ty) orelse return .rejected;
            if (arm_callee_info.comptime_bits != 0) return .rejected;
            if (arm_callee_info.param_types.len < z_hidden_param_count) return .rejected;
            if (arm_user_args.len != arm_callee_info.param_types.len - z_hidden_param_count) return .rejected;
            try arm.args.appendSlice(gpa, arm_user_args);
            try arm.ptypes.appendSlice(gpa, arm_callee_info.param_types.get(ip)[0..arm_callee_info.param_types.len]);
            arm.callee_ref = arm_callee_ref;
            arm.callee_func_idx = switch_callee_index;
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                if (zcu.z_expand_active.contains(switch_callee_index)) return .rejected;
                zcu.z_expand_active.put(gpa, switch_callee_index, {}) catch return .rejected;
                zcu.comp.mutex.unlock();
                defer zcu.comp.mutex.lock();
                pt.ensureFuncBodyUpToDate(switch_callee_index) catch return .rejected;
                _ = zcu.z_expand_active.swapRemove(switch_callee_index);
            }
            arm.child_ty = blk: {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                const switch_owner_nav = ip.indexToKey(switch_callee_index).func.owner_nav;
                if (zcu.frame_ty_of.get(switch_callee_index)) |owner_frame_ty| break :blk Type.fromInterned(owner_frame_ty);
                if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(switch_owner_nav)))) |owner_frame_ty|
                    break :blk Type.fromInterned(owner_frame_ty);
                return .rejected;
            };
            // Args prologue-dominated (.arg / constants).
            for (arm.args.items) |setup_arg| {
                const setup_arg_idx = setup_arg.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(setup_arg_idx)] == .arg) continue;
                return .rejected;
            }
        }
    }
    if (survey.sites.items.len == 0 and survey.arm_sites.items.len == 0 and survey.loop_site == null and
        survey.switch_site == null) return .rejected;
    // Join shape: arm stations + tail stations (all post-cond); sink shape: arms
    // converge on a single pre-driver station; plain arms: sites empty; straight: arms
    // empty. Sites stay in main order (pre always prefix); pre_station_count = marker count before
    // the anchor; the sink driver takes zero tail stations, co_cond must point at it.
    survey.pre_station_count = 0;
    if (cond_owner != null and survey.arm_sites.items.len == 2) {
        const anchor = cond_wrap orelse cond_owner.?;
        var seen_anchor = false;
        for (main_body) |body_member| {
            if (body_member == anchor) {
                seen_anchor = true;
                continue;
            }
            if (seen_anchor) continue;
            for (survey.sites.items) |site| {
                if (site.marker == body_member) survey.pre_station_count += 1;
            }
        }
    }
    survey.has_join_station = survey.arm_sites.items.len == 2 and
        survey.sites.items.len > 0 and survey.pre_station_count == 0;
    survey.has_sink_station = blk: {
        if (survey.arm_sites.items.len != 2 or survey.pre_station_count != 1 or
            survey.sites.items.len != 1) break :blk false;
        const owner_inst = cond_owner orelse break :blk false;
        const cond_operand: Air.Inst.Ref = datas[@intFromEnum(owner_inst)].pl_op.operand;
        const cond_operand_idx = cond_operand.toIndexAllowNone() orelse break :blk false;
        break :blk cond_operand_idx == survey.sites.items[0].marker;
    };
    // Deferred straight-alloc verdict (see the exclusion gate above): the one admitted
    // exception is the load-tail delivery slot, which every arm writes and nothing reads.
    if (straight_alloc_shape) {
        for (survey.straight_allocs.items) |straight_alloc| {
            var delivered = false;
            for (survey.arm_sites.items) |arm_site| {
                if (arm_site.delivery_slot) |slot| {
                    if (slot == straight_alloc) delivered = true;
                }
            }
            if (!delivered) {
                log.debug("comp survey decline step=straight-alloc", .{});
                return .rejected;
            }
        }
    }
    survey.z_ret = ret_inst orelse dispatch_ret orelse {
        log.debug("comp survey decline step=no-ret", .{});
        return .rejected;
    };
    // Tail ret must sit at the tail (first-entry fallthrough is done; isomorphic with the
    // leaf unified tail). Return-dispatch tail: the terminal ret lives in the dispatch
    // likely arm; the tail member is the dispatch cond itself (see RetDispatch).
    const tail_is_dispatch = if (survey.ret_dispatch) |dispatch|
        main_body[main_body.len - 1] == dispatch.cond
    else
        false;
    if (main_body[main_body.len - 1] != survey.z_ret and !tail_is_dispatch) {
        log.debug("comp survey decline step=tail-not-ret len={d} last={d} z-ret={d} ret-inst={d}", .{
            main_body.len,
            @intFromEnum(main_body[main_body.len - 1]),
            @intFromEnum(survey.z_ret),
            @intFromEnum(ret_inst.?),
        });
        return .rejected;
    }
    // Arm-shape non-void: ret operands must be constant (plain arms reference the
    // operand directly; the join-shape tail-station result_store takes over, this gate
    // skips).
    if (survey.arm_sites.items.len > 0 and survey.sites.items.len == 0 and
        survey.result_ty.toIntern() != .void_type) {
        const ret_operand: Air.Inst.Ref = dataOf(sema, survey.z_ret).un_op;
        if (ret_operand.toIndexAllowNone()) |ret_operand_idx| {
            // Non-constant tail: only the load-tail delivery carries it, where every arm
            // stores the station result into one local and the tail returns that local.
            if (!admitLoadTailDelivery(sema, survey, ret_operand_idx)) return .rejected;
        } else {
            survey.z_ret_value = ret_operand;
        }
    }
    // Loop fast path (loop_site hits take assembly directly; downstream straight/arm
    // gates all assume those shapes - loop shapes falling in would mutate (var-alloc
    // rewrite / dbg attach) then hit assembly-gate rejection -> residue leaks, so
    // short-circuit here). Downstream loop handling (params-take-frame / spill / dbg
    // pass2 / arg-source gate...) all assumes straight/arm shapes - for loop shapes
    // (sites/arm always empty in comparison) always rejects or always vacuous: spill
    // registration (segment-value scan) always empty, arg-source gate (sites traversal)
    // always empty. Only dbg pass2 (segment-attach lookup) always misses -> false
    // friendly-fire, so loop shapes must short-circuit first (rewrite + assembly take
    // directly, see params-take-frame / var framing in the rewrite zone + lowerCompLoop
    // in the assembly zone; reuse the same snapshot, no re-locating). Body-shape
    // (body_line) leading short-circuit criterion: top-level passthrough admits only wrap
    // + ret besides alloc / store (var-alloc sourced) / var-ptr (alloc sourced) / line
    // numbers / tail loads; other things -> the legacy path below (zero mutation). Arm shapes
    // always go the legacy path below (its loop_site stays null, untouched;
    // rewrite-zone var framing always in effect).
    if (survey.loop_site) |*pre_loop_site| if (pre_loop_site.body_line) {
        var body_pre_ok = true;
        for (main_body) |body_member| {
            const tag = tags[@intFromEnum(body_member)];
            if (tag == .block or tag == .ret or tag == .ret_safe) continue;
            if (tag == .arg or tag == .save_err_return_trace_index) continue;
            if (isDbgDecoration(tag)) continue;
            if (tag == .alloc) continue;
            if (tag == .store or tag == .store_safe) {
                const store_bin = datas[@intFromEnum(body_member)].bin_op;
                const dest_idx = store_bin.lhs.toIndex() orelse {
                    body_pre_ok = false;
                    break;
                };
                var dest_is_loop_alloc = false;
                for (pre_loop_site.alloc_defs.items) |alloc_def| if (alloc_def == dest_idx) {
                    dest_is_loop_alloc = true;
                    break;
                };
                if (!dest_is_loop_alloc) {
                    body_pre_ok = false;
                    break;
                }
                continue;
            }
            if (tag == .dbg_var_ptr or tag == .dbg_var_val or tag == .dbg_arg_inline) {
                const dbg_operand = datas[@intFromEnum(body_member)].pl_op.operand;
                const operand_idx = dbg_operand.toIndexAllowNone() orelse {
                    body_pre_ok = false;
                    break;
                };
                if (tags[@intFromEnum(operand_idx)] != .alloc) {
                    body_pre_ok = false;
                    break;
                }
                continue;
            }
            if (tag == .load) continue; // Second-increment tail load (return i; downstream
            // tail convergence recognizes)
            body_pre_ok = false;
            break;
        }
        if (body_pre_ok) {
            // Non-void R tail-convergence re-check (second-increment gate moved up, zero
            // mutation; same check inside assembly as defensive re-check).
            if (survey.result_ty.toIntern() != .void_type) {
                const ret_operand = dataOf(sema, survey.z_ret).un_op;
                if (ret_operand.toIndexAllowNone()) |operand_idx| {
                    if (pre_loop_site.alloc_defs.items.len != 1) return .rejected;
                    if (tagOf(sema, operand_idx) != .load) return .rejected;
                    const load_ty = dataOf(sema, operand_idx).ty_op.ty.toType();
                    if (load_ty.toIntern() != survey.result_ty.toIntern()) return .rejected;
                }
            }
            return .fast_loop;
        }
    };
    // Partition (zero mutation after the gate: pure list append, OOM means false):
    // pre_code splits by cond container position into the true pre-segment (entry) and
    // post-segment (Ra). Sema order kept: pre_code keeps main_body order, unique split
    // point.
    if (cond_owner != null and survey.arm_sites.items.len == 2) {
        const anchor = cond_wrap orelse cond_owner.?;
        var past_anchor = false;
        for (main_body) |body_member| {
            if (body_member == anchor) {
                past_anchor = true;
                continue;
            }
            for (survey.pre_code.items) |member| if (member == body_member) {
                try (if (past_anchor) &survey.pre_tail_code else &survey.pre_segment_code).append(gpa, member);
            };
        }
        // Partition (zero mutation after the gate): pre_code splits by cond container
        // position (always empty for pure shapes, the gate already guarantees).
    }
    // Pure-shape partition gate (zero mutation continued): applies to plain-arm cond
    // shapes (sites empty; sink/join shapes carry their own store gates below) - true
    // pre-segment holds line numbers only (entry runs once on first entry); post-segments
    // hold clonable pure shapes only (store [const value + result-chain dest] / line
    // numbers; Ra-dup clones per arm). Other shapes -> false.
    if (cond_owner != null and survey.sites.items.len == 0 and survey.arm_sites.items.len == 2) {
        for (survey.pre_segment_code.items) |pre_member| {
            const pre_tag = tagOf(sema, pre_member);
            if (!isDbgDecoration(pre_tag)) {
                // Load-tail delivery initializer: a constant store into the admitted
                // delivery slot. The slot is write-only by the whitelist proof (each arm
                // overwrites it before the tail load reads it), so its entry initializer is
                // dead on every road; the var-framing rewrite swaps its dest to the frame
                // slot like every other user, and the pre-segment emits verbatim once on
                // first entry.
                const slot_init = blk: {
                    if (pre_tag != .store and pre_tag != .store_safe) break :blk false;
                    const tail_load = survey.load_tail orelse break :blk false;
                    if (tagOf(sema, tail_load) != .load) break :blk false;
                    const store_bin = dataOf(sema, pre_member).bin_op;
                    const slot_operand = dataOf(sema, tail_load).ty_op.operand;
                    const dest_idx = store_bin.lhs.toIndexAllowNone() orelse break :blk false;
                    const slot_idx = slot_operand.toIndexAllowNone() orelse break :blk false;
                    break :blk dest_idx == slot_idx and store_bin.rhs.toIndexAllowNone() == null;
                };
                if (!slot_init) {
                    log.debug("comp survey decline step=pre-seg member={d} tag={s}", .{
                        @intFromEnum(pre_member), @tagName(pre_tag),
                    });
                    return .rejected;
                }
            }
        }
        for (survey.pre_tail_code.items) |pre_member| {
            const pre_tag = tagOf(sema, pre_member);
            switch (pre_tag) {
                .dbg_stmt, .dbg_empty_stmt => {},
                .load => {
                    // Load-tail delivery: the tail ret reads the local the arm delivery
                    // bypassed. The load is dead on every road (the child writes the result
                    // location) and admission proved nothing else reads it.
                    if (survey.load_tail == null or survey.load_tail.? != pre_member) {
                        log.debug("comp survey decline step=pre-tail-load member={d}", .{
                            @intFromEnum(pre_member),
                        });
                        return .rejected;
                    }
                },
                .store, .store_safe => {
                    const store_bin = dataOf(sema, pre_member).bin_op;
                    if (store_bin.rhs.toIndexAllowNone() != null) {
                        log.debug("comp survey decline step=pre-tail-store-value member={d}", .{
                            @intFromEnum(pre_member),
                        });
                        return .rejected; // Values must be
                    }
                    // constant (SSA never crosses segments)
                    if (!destIsResultChain(sema, store_bin.lhs, survey.result_arg)) {
                        log.debug("comp survey decline step=pre-tail-store-dest member={d}", .{
                            @intFromEnum(pre_member),
                        });
                        return .rejected;
                    }
                },
                else => {
                    log.debug("comp survey decline step=pre-tail-shape member={d} tag={s}", .{
                        @intFromEnum(pre_member), @tagName(pre_tag),
                    });
                    return .rejected;
                },
            }
        }
    }
    // Join gate: the true pre-segment holds only line numbers; pure pre-tail segments
    // hold only pure data (JOIN executes once; cross-suspend values go through spill
    // registration; calls / control flow / alloc -> other shapes). The plain-arm pure
    // gate above (takes effect when sites is empty).
    if (survey.has_join_station) {
        for (survey.pre_segment_code.items) |pre_member| {
            const pre_tag = tagOf(sema, pre_member);
            if (!isDbgDecoration(pre_tag)) return .rejected;
        }
        for (survey.pre_tail_code.items) |pre_member| {
            if (!compPureData(tags[@intFromEnum(pre_member)])) return .rejected;
        }
    }
    // z_ret gate: for non-void R, ret operands must be constant or defined inside post code
    // (SINK evaluates once; .arg / cross-segment SSA doesn't dominate SINK, banned).
    // Post code lands in segments[0] (B decodes first making sites non-empty, later code enters
    // segments); judged merged, emitted merged into pre_tail_code (SINK emits exactly once).
    if (survey.has_sink_station and survey.result_ty.toIntern() != .void_type) {
        const ret_operand = datas[@intFromEnum(survey.z_ret)].un_op;
        if (ret_operand.toIndexAllowNone()) |operand_idx| {
            var in_post = false;
            for (survey.pre_tail_code.items) |member| if (member == operand_idx) {
                in_post = true;
                break;
            };
            if (!in_post) for (survey.segments.items[0].items) |member| if (member == operand_idx) {
                in_post = true;
                break;
            };
            if (!in_post) return .rejected;
        }
    }
    // Post code (segments[0], same as above) merged into pre_tail_code (SINK executes once;
    // zero-mutation owned copy).
    if (survey.has_sink_station) try survey.pre_tail_code.appendSlice(gpa, survey.segments.items[0].items);
    // dbg follows values in pass2 (curing use-point dangling: var/ptr/inline pl_op
    // operands landing on segment values -> attach at the source segment tail;
    // constant/.arg sources dominate the whole function -> pin at top; marker/ret sources
    // -> other shapes explicitly rejected, no dangling).
    for (main_body) |inst| {
        switch (tags[@intFromEnum(inst)]) {
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {
                const dbg_operand = datas[@intFromEnum(inst)].pl_op.operand;
                const operand_idx = dbg_operand.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(operand_idx)] == .arg) continue;
                // Drop z_task-sourced dbg (z_task never enters the segment flow;
                // emission-chain-head derivation has no fixed attach point; pure decoration
                // has no value semantics, accepted as-is).
                {
                    var is_ztask = false;
                    for (survey.z_task_defs.items) |z_task_def| if (z_task_def == operand_idx) {
                        is_ztask = true;
                        break;
                    };
                    if (is_ztask) continue;
                }
                // marker sources: void children (dropped at emission, no substitute) ->
                // explicitly rejected; non-void children -> attach to this station's
                // post-segment, covered by load remap at rewrite time (loads sit at else heads
                // dominating segment tails).
                var is_marker = false;
                for (survey.sites.items, 0..) |site, site_idx| {
                    if (site.marker != operand_idx) continue;
                    is_marker = true;
                    if (site.child_r_ty.toIntern() == .void_type) return .rejected;
                    try survey.segments.items[site_idx].append(gpa, inst);
                    break;
                }
                if (is_marker) continue;
                if (operand_idx == survey.z_ret) return .rejected;
                var done = false;
                for (survey.pre_code.items) |member| if (member == operand_idx) {
                    try survey.pre_code.append(gpa, inst);
                    done = true;
                    break;
                };
                if (!done) {
                    for (survey.segments.items) |*segment| {
                        for (segment.items) |member| if (member == operand_idx) {
                            try segment.append(gpa, inst);
                            done = true;
                            break;
                        };
                        if (done) break;
                    }
                }
                if (!done) {
                    // Straight-line var-sourced dbg attach (operand = set alloc; attach to
                    // pre_code once on first entry, dominating all uses - post-rewrite
                    // operands are slot pointers, one attach never resurrects).
                    for (survey.straight_allocs.items) |straight_alloc| if (straight_alloc == operand_idx) {
                        try survey.pre_code.append(gpa, inst);
                        done = true;
                        break;
                    };
                }
                if (!done) return .rejected;
            },
            else => {},
        }
    }
    // Owned main-body copy (extra reallocation invalidates borrowed slices; station
    // args/ptypes already owned per station, see the gate section). Arm-shape
    // diagnostics (always runs after survey; locating silent-false inside gates, zero
    // production impact).
    try survey.owned_main_body.appendSlice(gpa, main_body);
    // Station arg-source gate (prologue .arg / constants used directly; pre sources reach
    // all stations through the frame (entry -> S via indirectbr, LLVM true dominance cut off,
    // station 1's direct link cut the same (probe comp-arg-from-prev-seg); setup-spill
    // registration, S segments fetch); segments immediate-predecessor sources (def in
    // segments[sk-1], computed
    // right after segments code inside this station's S segment) -> late mechanism (S-segment
    // segments code directly referenced then stored into the child frame; R-segment
    // child-frame loads pass back - first drive stores the value, resume reuses; probe
    // comp-arg-from-prev-seg is the spec). Limits: flat straight-line shapes only (arm
    // sink/join pre-chain setups sit before cond; crashing on uncomputed predecessor
    // sources); the source def's user set stays inside this station's inner call + this
    // segment (val-spill zero registration -> S-segment setup-spill never misreads); other
    // segments sources (multi-segment spans) / late segments / markers -> rejected
    // (frame-slot-grade promotion when needed). Other shapes -> false, zero mutation.)
    // Arg derivation chains member-ized (zero AIR mutation, list only): non-top-level-
    // member args (Sema-synthesized coercions like array_to_slice) must chain purely into
    // segments - chain links enter pre (once on first entry, dominating setup; R always
    // arg-back (child frame, never pre values). Chain = ty_op pure-derivation family
    // (bitcast / array_to_slice) + depth <= 2; roots in {straight set, pre members, .arg}
    // + constants (seg-member roots fail dominance -> other shapes). Zero regression: the
    // legacy path always rejects non-member args (in_pre miss -> sk gate); this adds
    // recognition.
    for (survey.sites.items) |site| {
        for (site.args.items) |setup_arg| {
            const setup_arg_idx = setup_arg.toIndexAllowNone() orelse continue;
            if (tags[@intFromEnum(setup_arg_idx)] == .arg) continue;
            var is_memory_resident = false;
            for (survey.pre_code.items) |member| if (member == setup_arg_idx) {
                is_memory_resident = true;
                break;
            };
            if (!is_memory_resident) for (survey.segments.items) |*segment| {
                for (segment.items) |member| if (member == setup_arg_idx) {
                    is_memory_resident = true;
                    break;
                };
                if (is_memory_resident) break;
            };
            if (is_memory_resident) continue;
            var cast_chain: [3]Air.Inst.Index = undefined;
            var cast_chain_len: usize = 0;
            var chain_inst = setup_arg_idx;
            var root_ok = false;
            for (0..2) |_| {
                const current_tag = tags[@intFromEnum(chain_inst)];
                if (current_tag != .bitcast and current_tag != .array_to_slice) break;
                if (cast_chain_len >= cast_chain.len) break;
                cast_chain[cast_chain_len] = chain_inst;
                cast_chain_len += 1;
                const cast_operand = datas[@intFromEnum(chain_inst)].ty_op.operand;
                if (cast_operand.toIndexAllowNone() == null) {
                    root_ok = true;
                    break;
                } // Constant root
                const root_operand = cast_operand.toIndexAllowNone().?;
                if (tags[@intFromEnum(root_operand)] == .arg) {
                    root_ok = true;
                    break;
                }
                var is_rooted = false;
                for (survey.straight_allocs.items) |straight_alloc| if (straight_alloc == root_operand) {
                    is_rooted = true;
                    break;
                };
                if (!is_rooted) {
                    for (survey.pre_code.items) |member| {
                        if (member == root_operand) {
                            is_rooted = true;
                            break;
                        }
                    }
                }
                if (is_rooted) {
                    root_ok = true;
                    break;
                }
                // Non-root: seg members -> dominance fails, reject; non-members -> keep
                // climbing (next round checks purity).
                var in_memory = false;
                for (survey.segments.items) |*segment| {
                    for (segment.items) |member| if (member == root_operand) {
                        in_memory = true;
                        break;
                    };
                    if (in_memory) break;
                }
                if (in_memory) break;
                chain_inst = root_operand;
            }
            if (!root_ok) continue; // Other shapes -> rejected by the legacy path below
            for (0..cast_chain_len) |chain_idx| {
                var dup = false;
                for (survey.pre_code.items) |member| if (member == cast_chain[chain_idx]) {
                    dup = true;
                    break;
                };
                if (!dup) try survey.pre_code.append(gpa, cast_chain[chain_idx]);
            }
        }
    }
    for (survey.sites.items, 0..) |site, site_idx| {
        for (site.args.items) |setup_arg| {
            const setup_arg_idx = setup_arg.toIndexAllowNone() orelse continue;
            if (tags[@intFromEnum(setup_arg_idx)] == .arg) continue;
            // Straight-line var args (&var) pass straight through (post-rewrite they are
            // entry-derived slot pointers dominating the whole function, same class as .arg
            // / constants; spill registration banned - slot pointers are not storable
            // values, registering means dangling).
            var is_varg = false;
            for (survey.straight_allocs.items) |straight_alloc| if (straight_alloc == setup_arg_idx) {
                is_varg = true;
                break;
            };
            if (is_varg) continue;
            var in_pre = false;
            for (survey.pre_code.items) |member| if (member == setup_arg_idx) {
                in_pre = true;
                break;
            };
            if (in_pre) {
                var known = false;
                for (survey.spill_values.items) |spill_val| if (spill_val == setup_arg_idx) {
                    known = true;
                    break;
                };
                if (!known) try survey.spill_values.append(gpa, setup_arg_idx);
                continue;
            }
            if (survey.arm_sites.items.len != 0 or site_idx == 0) return .rejected;
            var in_prev_seg = false;
            for (survey.segments.items[site_idx - 1].items) |member| if (member == setup_arg_idx) {
                in_prev_seg = true;
                break;
            };
            if (!in_prev_seg) return .rejected;
            // Immediate-predecessor-source user-set limit (no val-spill registration; keeps
            // other post-segment users from causing setup-spill misreads).
            var walker = FindWalker{ .sema = sema };
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |cursor| {
                const user: Air.Inst.Index = @enumFromInt(cursor);
                if (user == setup_arg_idx) continue;
                const outcome = try walker.visit(user, .{ .find = setup_arg_idx });
                if (!outcome.ok) return .rejected;
                if (!outcome.found) continue;
                switch (tags[@intFromEnum(user)]) {
                    .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                    .call => {
                        if (user == site.inner) continue;
                        return .rejected;
                    },
                    else => {
                        var inside = false;
                        for (survey.segments.items[site_idx - 1].items) |segment_member| if (segment_member == user) {
                            inside = true;
                            break;
                        };
                        // The tail return is served by the value's spill slot instead of the
                        // direct link: the segment dominance gate below registers it (the
                        // ret-use branch) and places the load where it dominates the result
                        // store.
                        if (!inside and user != survey.z_ret and
                            !retDispatchRetOf(survey, user)) return .rejected;
                    },
                }
            }
            continue;
        }
    }
    // Segment dominance gate (LLVM true dominance: resume may skip pre and any segment
    // head; segment values serve only their own segment + dbg; the last segment (post)
    // additionally admits tail ret operands; cross-segment value flows -> frame. Other
    // shapes -> false, zero mutation.)
    {
        log.debug("comp survey stage={s} func={}", .{ "spill-registration", @intFromEnum(func_index) });
        const segment_count: usize = survey.segments.items.len; // segments[0..N-1]; pre takes the sentinel slot
        // segment_count
        for (0..segment_count + 1) |segment_idx| {
            const segment: []const Air.Inst.Index = if (segment_idx == segment_count)
                survey.pre_code.items
                else
                survey.segments.items[segment_idx].items;
            const is_post = segment_idx + 1 == segment_count;
            for (segment) |member| {
                // Skip loop var-framing sources (at rewrite time the walker
                // wholesale-replaces with frame slots + !ok fail-fast; the legacy path's
                // loop_site stays null, untouched).
                if (survey.loop_site) |*loop_site| {
                    var is_valloc = false;
                    for (loop_site.alloc_defs.items) |alloc_def| if (alloc_def == member) {
                        is_valloc = true;
                        break;
                    };
                    if (is_valloc) continue;
                }
                var walker = FindWalker{ .sema = sema };
                const inst_count: u32 = @intCast(sema.air_instructions.len);
                for (0..inst_count) |cursor| {
                    const user: Air.Inst.Index = @enumFromInt(cursor);
                    if (user == member) continue;
                    if (!reach_set.contains(user)) continue;
                    const outcome = try walker.visit(user, .{ .find = member });
                    if (!outcome.ok) return .rejected;
                    if (!outcome.found) continue;
                    // Skip in-guard use points (guards emit in place with the segment flow;
                    // in-block edges adjacent in order keep dominance valid, with emission-order
                    // cross-checking as backstop; block bodies opaque to the
                    // segment gate would friendly-fire - RefWalker never enters bodies, so this
                    // is the only explicit skip).
                    if (inGuard(sema, guard_blocks.items, user)) continue;
                    // z_task defs: chain use points are re-derived + remapped by the chain
                    // expansion, so the segment rules do not apply to them (the def itself
                    // travels the flow like any other member).
                    var is_z_task_def = false;
                    for (survey.z_task_defs.items) |z_task_def| if (z_task_def == member) {
                        is_z_task_def = true;
                        break;
                    };
                    if (is_z_task_def and inEarlyRetChain(sema, survey, user)) continue;
                    switch (tags[@intFromEnum(user)]) {
                        .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                        .ret, .ret_safe => {
                            if ((user == survey.z_ret or retDispatchRetOf(survey, user)) and
                                is_post) continue; // Same-segment (post)
                            // source used directly
                            // Cross-segment source + tail ret use point -> spill registration
                            // (loads sit at last-station else heads, dominating result_store).
                            // The dispatch sibling ret shares the terminal delivery (see RetDispatch).
                            if (user == survey.z_ret or retDispatchRetOf(survey, user)) {
                                var known = false;
                                for (survey.spill_values.items) |spill_val| if (spill_val == member) {
                                    known = true;
                                    break;
                                };
                                if (!known) try survey.spill_values.append(gpa, member);
                                try survey.spill_uses.append(gpa, .{ .user = user, .value = member });
                                continue;
                            }
                            return .rejected;
                        },
                        else => {
                            // Station inner call args: pre sources serve any station (setup-spill
                            // links); segments[j] needs station number > j; the rest must be
                            // same-segment. Ordinary calls (non-station inner) share the mechanism
                            // with other instructions - in-segment def-use directly linked (LLVM
                            // in-segment SSA); cross-segment args take val-spill fetch remap.
                            if (tags[@intFromEnum(user)] == .call) {
                                var is_site_inner = false;
                                for (survey.sites.items, 0..) |site, site_idx| {
                                    if (site.inner != user) continue;
                                    is_site_inner = true;
                                    // li==segment_count is the pre sentinel (station-gate setup-spill);
                                    // other li means segments[li].
                                    if (segment_idx != segment_count and site_idx <= segment_idx) return .rejected;
                                    break;
                                }
                                if (is_site_inner) continue;
                                // Ordinary calls: fall to the generic segment check (same-segment
                                // inside / post-segment val-spill registration).
                            }
                            var inside = false;
                            for (segment) |post_member| if (post_member == user or
                                traceRestoreHolds(sema, post_member, user))
                            {
                                inside = true;
                                break;
                            };
                            if (inside) continue;
                            // Val-spill: post-segment uses -> frame registration (use points
                            // inside late segments; early segments / elsewhere -> rejected; inner
                            // other-stations handled in the upper branch, non-segment-member markers
                            // never reach here).
                            var in_later = false;
                            const later_start: usize = if (segment_idx == segment_count) 0 else segment_idx + 1;
                            for (later_start..survey.segments.items.len) |later_idx| {
                                for (survey.segments.items[later_idx].items) |later_member| if (later_member == user) {
                                    in_later = true;
                                    break;
                                };
                                if (in_later) break;
                            }
                            if (!in_later) return .rejected;
                            var known = false;
                            for (survey.spill_values.items) |spill_val| if (spill_val == member) {
                                known = true;
                                break;
                            };
                            if (!known) try survey.spill_values.append(gpa, member);
                            try survey.spill_uses.append(gpa, .{ .user = user, .value = member });
                        },
                    }
                }
            }
        }
    }
    log.debug("comp survey stage={s} func={}", .{ "marker-gate", @intFromEnum(func_index) });
    // Marker use-point gate (per station; runs on owned bodies, borrows detached):
    // non-dbg use points -> other shapes (`_ =` drops have zero use points, no rewrite in
    // this increment). Walker all-ok pre-verified (the rewrite section deterministically
    // re-runs the same input; post-gate !ok means a gate bug -> fail-fast, no silent
    // miscompiles; rolling back (return false) allowed only in gate sections (zero
    // mutation), never after rewriting starts.) Marker use-point gate (per station): void
    // children -> non-dbg use points mean other shapes; non-void children -> use points
    // register spill (marker-spill: in-station-segment direct uses take else-head load
    // global remap; any cross-segment (post-segment/z_ret) makes all use points fetch per
    // segment; early segments (use-before-def) / elsewhere -> rejected).
    for (survey.sites.items, 0..) |site, site_idx| {
        const site_marker = site.marker;
        const nonvoid_marker = site.child_r_ty.toIntern() != .void_type;
        var walker = FindWalker{ .sema = sema };
        const inst_count: u32 = @intCast(sema.air_instructions.len);
        for (0..inst_count) |cursor| {
            const user: Air.Inst.Index = @enumFromInt(cursor);
            if (user == site_marker) continue;
            if (!reach_set.contains(user)) continue;
            const outcome = try walker.visit(user, .{ .find = site_marker });
            if (!outcome.ok) return .rejected;
            if (!outcome.found) continue;
            switch (tags[@intFromEnum(user)]) {
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {
                    if (!nonvoid_marker) continue;
                    // Non-void marker dbg: register (pass2 already attached to the station
                    // segment, covered by either emission choice).
                    var known = false;
                    for (survey.zspill_marks.items) |spill_mark| if (spill_mark.marker == site_marker) {
                        known = true;
                        break;
                    };
                    if (!known) try survey.zspill_marks.append(gpa, .{ .marker = site_marker, .site_idx = site_idx });
                    // Markers enter spill_values to take frame slots (exact slot types = child R).
                    {
                        var has_spill = false;
                        for (survey.spill_values.items) |spill_val| if (spill_val == site_marker) {
                            has_spill = true;
                            break;
                        };
                        if (!has_spill) try survey.spill_values.append(gpa, site_marker);
                    }
                    try survey.spill_uses.append(gpa, .{ .user = user, .value = site_marker });
                    continue;
                },
                else => {
                    // pre-driver cond condition-bit consumption (values travel frame spill
                    // slots, R_sel routes via frame load; the original cond orphaned; emission
                    // in pre-chain + SINK. Non-pre follows below).
                    if (site_idx < survey.pre_station_count and cond_owner != null and user == cond_owner.?) {
                        if (!nonvoid_marker) return .rejected; // void values cannot serve as conditions
                        // (fail-fast)
                        // pre args must use .arg / constants directly (setup runs once on first
                        // entry, entry dominates; segment values -> later).
                        for (site.args.items) |arg_ref| {
                            const alloc_idx = arg_ref.toIndexAllowNone() orelse continue;
                            if (tags[@intFromEnum(alloc_idx)] == .arg) continue;
                            return .rejected;
                        }
                        var known = false;
                        for (survey.zspill_marks.items) |spill_mark| if (spill_mark.marker == site_marker) {
                            known = true;
                            break;
                        };
                        if (!known) try survey.zspill_marks.append(gpa, .{ .marker = site_marker, .site_idx = site_idx });
                        {
                            var has_spill = false;
                            for (survey.spill_values.items) |spill_val| if (spill_val == site_marker) {
                                has_spill = true;
                                break;
                            };
                            if (!has_spill) try survey.spill_values.append(gpa, site_marker);
                        }
                        try survey.spill_uses.append(gpa, .{ .user = user, .value = site_marker });
                        continue;
                    }
                    if (!nonvoid_marker) return .rejected;
                    // Register (dedupe markers; record all use points, emission picks either).
                    var known = false;
                    for (survey.zspill_marks.items) |spill_mark| if (spill_mark.marker == site_marker) {
                        known = true;
                        break;
                    };
                    if (!known) try survey.zspill_marks.append(gpa, .{ .marker = site_marker, .site_idx = site_idx });
                    // Markers enter spill_values to take frame slots (exact slot types = child R).
                    {
                        var has_spill = false;
                        for (survey.spill_values.items) |spill_val| if (spill_val == site_marker) {
                            has_spill = true;
                            break;
                        };
                        if (!has_spill) try survey.spill_values.append(gpa, site_marker);
                    }
                    try survey.spill_uses.append(gpa, .{ .user = user, .value = site_marker });
                    // Early segments / elsewhere -> rejected (post-segments + tail ret admitted
                    // after registration). Membership counts the early-return container's
                    // predicate chain as part of the segment it sits in (see segFlowHolds).
                    // The dispatch sibling ret shares the terminal delivery (see RetDispatch).
                    if (user == survey.z_ret or retDispatchRetOf(survey, user)) continue;
                    var in_later = false;
                    for (site_idx..survey.segments.items.len) |j| {
                        if (segFlowHolds(sema, survey, survey.segments.items[j].items, user)) {
                            in_later = true;
                            break;
                        }
                    }
                    if (!in_later) return .rejected;
                },
            }
        }
    }
    // comp param use-point pre-verification (owned bodies; the rewrite section
    // deterministically re-runs the same input; post-gate !ok means a gate bug ->
    // fail-fast; admitted shapes: station inner call args / segmented pure stores / dbg /
    // tail ret; other shapes -> false explicitly rejected).
    for (survey.owned_main_body.items) |arg_inst| {
        if (tags[@intFromEnum(arg_inst)] != .arg) continue;
        var walker = FindWalker{ .sema = sema };
        const inst_count: u32 = @intCast(sema.air_instructions.len);
        for (0..inst_count) |cursor| {
            const user: Air.Inst.Index = @enumFromInt(cursor);
            if (user == arg_inst) continue;
            if (!reach_set.contains(user)) continue;
            const outcome = try walker.visit(user, .{ .find = arg_inst });
            if (!outcome.ok) return .rejected;
            if (!outcome.found) continue;
            switch (tags[@intFromEnum(user)]) {
                // Arm-shape cond: cond-bit consumption of prologue args legal (cond kept in
                // place; at rewrite time arg -> frame load remap, prologue dominates the whole
                // function; straight shapes have no cond, this branch reachable only for arm
                // shapes).
                .call, .cond_br, .switch_br, .loop_switch_br, .dbg_var_ptr, .dbg_var_val,
                .dbg_arg_inline, .ret, .ret_safe, .store, .store_safe => continue,
                else => {
                    if (!compPureData(tags[@intFromEnum(user)])) return .rejected;
                },
            }
        }
    }
    // Child-frame max sizing (logical union single slot: maxUnionTy; any child alignment
    // exceeding the slot -> false. Probe frames all u32 tuples, always passing; hetero
    // big-alignment -> true union. Other shapes -> false, zero mutation.) Straight-line
    // sites / in-arm arm_sites pick one (mutually exclusive, the gate section already
    // guarantees). Loop single station (loop_site sole source; sites/arm both empty, the
    // gate section already guarantees).
    log.debug("comp survey stage={s} func={}", .{ "child-ty", @intFromEnum(func_index) });
    survey.max_child_ty = if (survey.sites.items.len > 0)
        survey.sites.items[0].child_ty
    else if (survey.arm_sites.items.len > 0)
        survey.arm_sites.items[0].child_ty
    else if (survey.loop_site) |*body_loop_site|
        body_loop_site.child_ty
    else if (survey.switch_site) |*switch_site|
        switch_site.arms.items[0].child_ty
    else gateFail("no relational child-type source"); // All four sources empty returns .rejected at the gate above.
    if (survey.sites.items.len > 0) {
        for (survey.sites.items[1..]) |site|
            survey.max_child_ty = maxUnionTy(survey.max_child_ty, site.child_ty, zcu);
        for (survey.sites.items) |site| {
            const child_align = site.child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const max_child_align = survey.max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (child_align > max_child_align) return .rejected;
        }
    } else if (survey.arm_sites.items.len > 0) {
        for (survey.arm_sites.items[1..]) |arm_site|
            survey.max_child_ty = maxUnionTy(survey.max_child_ty, arm_site.child_ty, zcu);
        for (survey.arm_sites.items) |arm_site| {
            const child_align = arm_site.child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const max_child_align = survey.max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (child_align > max_child_align) return .rejected;
        }
    } else if (survey.loop_site) |*body_loop_site| {
        // cond-bit consumption twin stations: cond/body station frames may hetero-type -
        // child slots take max union (same mechanism as straight multi-station), alignment
        // checked likewise.
        if (body_loop_site.cond_site) {
            survey.max_child_ty = maxUnionTy(survey.max_child_ty, body_loop_site.cond_child_ty, zcu);
            const child_align = body_loop_site.cond_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const max_child_align = survey.max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (child_align > max_child_align) return .rejected;
        }
    } else if (survey.switch_site) |*switch_site| {
        // switch containers: arm frames may hetero-type (child slot max union, alignment
        // checked likewise).
        for (switch_site.arms.items[1..]) |arm|
            survey.max_child_ty = maxUnionTy(survey.max_child_ty, arm.child_ty, zcu);
        for (switch_site.arms.items) |arm| {
            const child_align = arm.child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const max_child_align = survey.max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (child_align > max_child_align) return .rejected;
        }
    }
    // No result max-union: child results travel stack allocs + spill frame slots.
    // Gate-check the true Task type (rolling back the canceling bit needs typed bitcast,
    // cancelPtr-isomorphic three-level lookup; miss -> false. Other shapes -> false, zero
    // mutation.)
    log.debug("comp survey stage={s} func={}", .{ "task-ty", @intFromEnum(func_index) });
    survey.task_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_task_types.get(func_index)) |task_idx| break :blk Type.fromInterned(task_idx);
        if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |task_idx|
            break :blk Type.fromInterned(task_idx);
        if (func.generic_owner != .none) {
            const generic_owner_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(generic_owner_nav)))) |task_idx|
                break :blk Type.fromInterned(task_idx);
        }
        return .rejected;
    };
    return .proceed;
}


// ==== Part 14: plant assembly (Prepare/Front/Flat/Else) + lowerCompPlant/Compositor ====
/// Pre-emission precondition check over the survey (see docs/discussions/2026-09-14-flat-cfg-spike.md
/// §1.12): re-derive every fact the assemblers later take with `orelse gateFail(...)` once the
/// survey is final and before any assembler runs. A gate/emitter disagreement then declines the
/// shape with a logged reason -- the caller restores the snapshot and the leftover markers keep
/// the baseline TODO -- instead of panicking inside an assembler where no decline exists. The
/// void station-less arm showed why: admission let it through and the emitter's fail-fast fired
/// where no decline existed, so the fix had to patch that one site instead of the precondition set.
/// The assemblers keep their fail-fast as an unreachable backstop. A check stricter than the gate
/// shows up at once as a corpus regression; a looser one can only leave that old panic behind.
fn plantPreconditionViolation(survey: *const PlantSurvey) ?[]const u8 {
    const non_void_result = survey.result_ty.toIntern() != .void_type;
    // Every non-void delivery road stores through the result pointer, which derives from
    // this arg (plantPrepare's own prologue already declines without it; restated here so
    // the precondition set reads complete in one place).
    if (non_void_result and survey.result_arg == null) return "non-void result without the result arg";
    for (survey.sites.items, 0..) |site, station_idx| {
        // A non-void station that emission actually allocates for writes its result into a
        // prologue-synthesized slot. Pre-driven stations are exempt: their children write
        // frame slots directly, so emission never reads `alloc` for them.
        if (station_idx < survey.pre_station_count) continue;
        if (site.child_r_ty.toIntern() != .void_type and site.alloc == null)
            return "non-void station without the prologue alloc";
    }
    for (survey.zspill_marks.items) |mark| {
        // Marker fetch indexes `sites[mark.site_idx]` and reads the spill slot the gate
        // registered together with the mark.
        if (mark.site_idx >= survey.sites.items.len) return "zspill mark site index out of range";
        if (spillIndexOf(survey, mark.marker) == null) return "zspill marker without a spill slot";
    }
    // Single site-less arm: the road that skips the station carries the tail ret constant
    // into the result location (a void road carries nothing). Admission promises that
    // constant for this shape, so a null here is drift rather than a user error.
    if (survey.arm_sites.items.len == 1 and non_void_result and survey.z_ret_value == null)
        return "non-void single-arm tail without the ret constant";
    return null;
}

/// Type/frame derivation, AIR rewrite and dispatch-table emission for compositor
/// lowering. Working storage (writer/z_main/dispatch_ids/z_cont_id) lives in the caller
/// frame and arrives by pointer (ctx borrows it, see PlantCtx); derived products
/// escape through the ctx fill at the tail; survey mutations (site allocs/args sync)
/// travel via the survey pointer. Exits: false = overall reject (three pre-append
/// rollbackable gates, the precondition verifier and two rewrite late-gates); true = proceed
/// to front assembly.
fn plantPrepare(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
    survey: *PlantSurvey,
    writer: *LowerWriter,
    z_main: *std.ArrayListUnmanaged(Air.Inst.Index),
    dispatch_ids: *std.ArrayListUnmanaged(u32),
    z_cont_id: *u32,
    ctx: *PlantCtx,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    // ===== Rewrite point (no rollback after the gate; walker !ok -> unreachable fail-fast)
    // =====
    const actor_ty = actorRetTyOf(zcu) orelse return false; // Before appends, rollbackable
    const base_refs = try BaseRefs.derive(pt, actor_ty);
    const u32_ref = base_refs.u32_ref;
    const usize_ref = base_refs.usize_ref;
    const u32_ptr_ref = base_refs.u32_ptr_ref;
    const anyopaque_ptr_ty = base_refs.anyopaque_ptr_ty;
    const anyopaque_ptr_ref = base_refs.anyopaque_ptr_ref;
    const opt_anyopaque_ty = base_refs.opt_anyopaque_ty;

    // Frame type {pc:u32, params.., child} (single-station union-of-one is the slot itself;
    // plus max + bitcast) + registration. Loop var frame slots (fixed frame zone, before
    // child slots; moved forward the same way as leaf `plant var framing` - the comp
    // Legacy path has no var framing; the loop branch registers first here (slot pointers
    // derived at entry, see the prologue section).
    var frame = FrameLayout{};
    defer frame.deinit(gpa);
    const frame_ty: Type = blk: {
        try frame.appendPc(gpa);
        var param_idx: u32 = 0;
        for (survey.owned_main_body.items) |inst| {
            // Slice hygiene: fetch tags live per item at rewrite time (appends may
            // reallocate, entry slices dangle, see below).
            if (tagOf(sema, inst) != .arg) continue;
            param_idx += 1;
            if (param_idx > survey.user_count) break;
            try frame.appendParam(gpa, dataOf(sema, inst).arg.ty.toType().toIntern());
        }
        if (survey.loop_site) |*frame_loop_site| {
            for (frame_loop_site.alloc_tys.items) |alloc_ty| {
                _ = try frame.appendVar(gpa, alloc_ty.toIntern());
            }
        }
        // Straight-line var slots (starting at var_base + loop slot count, pointee value
        // types; child / carriers / spill derived after, shifted back).
        for (survey.straight_tys.items) |alloc_ty| {
            _ = try frame.appendVar(gpa, alloc_ty.toIntern());
        }
        _ = try frame.appendChild(gpa, survey.max_child_ty.toIntern());
        // Carriers (cross-segment values stored in the frame, SSA never crosses cond:
        // one slot each for frame/task/result, three fixed slots; straight shapes share the
        // layout ignoring it (24B constant overhead, the spawn side auto-aligns via
        // frame_ty_of).
        try frame.appendCarriers(
            gpa,
            anyopaque_ptr_ty.toIntern(),
            anyopaque_ptr_ty.toIntern(),
            opt_anyopaque_ty.toIntern(),
        );
        // Child results travel stack allocs + spill frame slots (no dedicated result
        // slot; layout fixed).
        // loop cond-station res slot (non-void cond child results read back; position =
        // spill_base fixed - loop shapes always have empty spill_values (no val-spill
        // registration, sites=0), no slot-order conflict, assembly references the same).
        if (survey.loop_site) |*loop_site| if (loop_site.cond_site) {
            _ = try frame.appendSpillLike(gpa, loop_site.cond_child_r_ty.toIntern());
        };
        // spill slots (val-spill: one slot per cross-segment value, registration order,
        // exact types; empty registration means zero slots).
        for (survey.spill_values.items) |spill_val| {
            const view = airViewOf(sema);
            _ = try frame.appendSpillLike(gpa, view.typeOf(spill_val.toRef(), ip).toIntern());
        }
        // Crossing slots (loop resume-road values: head defs used past the marker; one
        // slot per def in registration order, exact types snapshotted for assembly;
        // appended after spills so no existing numbering shifts).
        if (survey.loop_site) |*loop_ref| {
            const view = airViewOf(sema);
            for (loop_ref.cross_defs.items) |cross_def| {
                const cross_ty = view.typeOf(cross_def.toRef(), ip);
                _ = try frame.appendSpillLike(gpa, cross_ty.toIntern());
                try loop_ref.cross_tys.append(gpa, cross_ty);
            }
        }
        break :blk try frame.tupleType(gpa, pt);
    };
    const frame_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(frame_ty)).toIntern());
    // Slot bases come from the layout builder (group positions replace the hand-derived
    // `+1/+2/+3` chain; the layout rationale lives on the FrameLayout contract).
    const var_base: u32 = frame.varBase();
    const child_slot: u32 = frame.childSlot();
    // Carrier slots (frame/task/result; derivation rules above, no magic values in
    // indices).
    const carrier_frame: u32 = frame.carrierFrame();
    const carrier_task: u32 = frame.carrierTask();
    const carrier_result: u32 = frame.carrierResult();
    // Spill slot base = after carriers (marker frame slots take the generic spill
    // registration order).
    const spill_base: u32 = frame.spillBase();
    // Crossing slot base = after spill slots (+1 past the loop cond-station res slot,
    // which squats spill_base when present; loop val-spills never coexist, counted
    // defensively all the same).
    var cond_reserve: u32 = 0;
    if (survey.loop_site) |*loop_ref| cond_reserve = @intFromBool(loop_ref.cond_site);
    const cross_base: u32 = spill_base + @as(u32, @intCast(survey.spill_values.items.len)) +
        cond_reserve;
    const task_arg_idx = survey.task_arg orelse return false; // The gate count guarantees the task slot
    // exists, belt and suspenders (before appends, rollbackable)
    // Map z_task defs to bitcast(task_arg) in place (identical to the leaf-side mapping: the
    // Sema-side z_task type is already the true *@Task(), so only the tag swaps and the
    // operand becomes the task parameter; use points stay untouched - the member rule for
    // their availability is the ordinary segment/spill one).
    for (survey.z_task_defs.items) |z_task_def| {
        if (tagOf(sema, z_task_def) != .@"z_task") continue;
        const z_task_ty = dataOf(sema, z_task_def).ty_op.ty;
        setTag(sema, z_task_def, .bitcast);
        dataPtrOf(sema, z_task_def).* = .{
            .ty_op = .{ .ty = z_task_ty, .operand = task_arg_idx.toRef() },
        };
    }
    // Take frame/result arg positions (hidden param order task/frame/result; the gate
    // count guarantees arg_count>=3).
    var frame_arg: Air.Inst.Index = undefined;
    {
        var arg_count: u32 = 0;
        for (survey.owned_main_body.items) |inst| {
            if (tagOf(sema, inst) != .arg) continue;
            arg_count += 1;
            if (arg_count == survey.user_count + 2) frame_arg = inst;
        }
    }
    const frame_aref = frame_arg.toRef();
    // Keep passthrough (args/dbg stay in the main body).
    for (survey.owned_main_body.items) |inst| {
        switch (tagOf(sema, inst)) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index =>
                try z_main.append(gpa, inst),
            // dbg family deferred (see the loop below the prologue): pass2 pins `.arg`
            // sources here, but the params-take-frame rewrite swaps that operand to a
            // prologue load appended after this loop, so emitting the decoration here would
            // order a use before its def (zassert proves it). Attached ones (segment /
            // pre_code / straight-alloc operands) travel with their container.
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {},
            else => {},
        }
    }
    // prologue (isomorphic with leaf): casted/pc_ptr/base + param stores/loads + dispatch
    // + label0.
    const frame_access = try emitFrameAccess(writer, frame_ptr_ref, frame_aref, u32_ptr_ref, usize_ref);
    const casted_idx = frame_access.casted_idx;
    const pc_ptr_idx = frame_access.pc_ptr_idx;
    const base_idx = frame_access.base_idx;
    try z_main.appendSlice(gpa, &.{ casted_idx, base_idx }); // Missing piece filled back,
    // isomorphic with leaf
    // Arm shape: pc freshly derived inside the suspend arm instead; pc_ptr never enters
    // the body (flat orphan, invisible, zero overhead).
    if (survey.arm_sites.items.len == 0) try z_main.append(gpa, pc_ptr_idx);
    // Non-void R: pre-synthesize the result pointer (isomorphic with leaf: unwrap
    // result_arg -> bitcast *R; chunks must not reference .arg directly, otherwise Liveness
    // treats args as dead after main-body use).
    var result_ptr_ref: ?Air.Inst.Ref = null;
    // Arm shape: result freshly derived inside Ra-dup instead (no cross-segment SSA);
    // join-shape tail-station result_store needs prologue pre-synthesis.
    if (survey.result_ty.toIntern() != .void_type and
        (survey.arm_sites.items.len == 0 or survey.sites.items.len > 0)) {
        const result_arg_ref = survey.result_arg orelse return false; // Before appends, rollbackable
        const result = try emitResultPointer(
            pt,
            writer,
            anyopaque_ptr_ref,
            result_arg_ref.toRef(),
            survey.result_ty,
        );
        result_ptr_ref = result.ref;
        try z_main.appendSlice(gpa, &result.insts);
    }
    // Non-void station results take stack allocs (prologue top level dominates the whole
    // function; exact R). Pre-driven stations skip allocs: children write frame slots
    // directly, zero alloc.
    for (survey.sites.items, 0..) |*site, station_idx| {
        if (station_idx < survey.pre_station_count) continue;
        if (site.child_r_ty.toIntern() == .void_type) continue;
        const alloc_inst = try writer.appendInstIndex(.{
            .tag = .alloc, .data = .{ .ty = try pt.singleMutPtrType(site.child_r_ty) } });
        site.alloc = alloc_inst;
        try z_main.append(gpa, alloc_inst);
    }
    // Precondition check once the survey is final: a shape whose promised result slot, marker
    // spill or tail constant is missing declines here, where the caller's snapshot still
    // restores cleanly, instead of failing fast inside an assembler where no decline exists.
    if (plantPreconditionViolation(survey)) |reason| {
        log.debug("comp plant bail func={} site=precondition reason={s}", .{
            @intFromEnum(func_index), reason,
        });
        return false;
    }
    // params take frame (arg->load rewrite; stores belong to the drive/spawn side, actors
    // only load - same as the leaf lowering).
    {
        var walker = RefWalker{ .sema = sema };
        var param_idx: u32 = 0;
        for (survey.owned_main_body.items) |arg_inst| {
            // Slice hygiene: appends inside loops may reallocate; fetch live per item (file
            // discipline).
            if (tagOf(sema, arg_inst) != .arg) continue;
            param_idx += 1;
            if (param_idx > survey.user_count) break;
            const field: u32 = param_idx; // param slot = ordinal (pc takes 0)
            const param = try emitParamLoad(pt, writer, casted_idx, arg_inst, field);
            const param_load = param.load;
            try z_main.appendSlice(gpa, &.{ param.field_ptr, param_load });
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |j| {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == arg_inst) continue;
                const outcome = try walker.visit(user, .{
                    .replace = .{ .old = arg_inst, .new = param_load.toRef() },
                });
                if (!outcome.ok) gateFail("param remap walker re-run failed"); // Same input fully verified ok at the gate section;
                // deterministic re-runs must be ok
            }
            // Sync station args (each station's census copied the old .arg, now swapped to
            // load; same for in-arm stations; same for loop stations).
            for (survey.sites.items) |*site| {
                for (site.args.items) |*arg_slot| {
                    if (arg_slot.toIndexAllowNone()) |arg_idx| {
                        if (arg_idx == arg_inst) arg_slot.* = param_load.toRef();
                    }
                }
            }
            for (survey.arm_sites.items) |*arm_site| {
                for (arm_site.args.items) |*arg_slot| {
                    if (arg_slot.toIndexAllowNone()) |arg_idx| {
                        if (arg_idx == arg_inst) arg_slot.* = param_load.toRef();
                    }
                }
            }
            if (survey.loop_site) |*loop_site| {
                for (loop_site.args.items) |*arg_slot| {
                    if (arg_slot.toIndexAllowNone()) |arg_idx| {
                        if (arg_idx == arg_inst) arg_slot.* = param_load.toRef();
                    }
                }
            }
        }
    }
    // Loop var-framing rewrite (isomorphic with leaf `plant var framing`: swap all alloc
    // users to entry-derived slot pointers; walker full flat scan; same input verified at
    // the gate section, rewrite-time !ok means a gate bug -> fail-fast, no silent
    // miscompiles). Position: after params-take-frame (rewrite-time appends don't
    // interfere; slice hygiene fetches live per item, see above). The legacy path's
    // loop_site==null always means zero rewriting, zero mutation.
    if (survey.loop_site) |*var_loop_site| {
        var walker = RefWalker{ .sema = sema };
        for (var_loop_site.alloc_defs.items, 0..) |alloc_def, alloc_idx| {
            const var_field_idx: u32 = var_base + @as(u32, @intCast(alloc_idx));
            // Slot pointer types = `*T` (pointee synthesized via singleMutPtr; isomorphic
            // with leaf line 1132, never use Data.ty directly).
            const var_ty = var_loop_site.alloc_tys.items[alloc_idx];
            const var_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(var_ty)).toIntern());
            const field_ptr = try writer.appendFieldPtr(var_ptr_ref, casted_idx.toRef(), var_field_idx);
            try z_main.append(gpa, field_ptr);
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |cursor| {
                const user: Air.Inst.Index = @enumFromInt(cursor);
                if (user == alloc_def) continue;
                const outcome = try walker.visit(user, .{
                    .replace = .{ .old = alloc_def, .new = field_ptr.toRef() },
                });
                if (!outcome.ok) return false;
            }
        }
    }
    // Straight-line var promotion rewrite (isomorphic with loop blocks: swap all alloc
    // users to entry-derived slot pointers; walker full flat scan; rewrite-time !ok means
    // a gate bug -> fail-fast; straight slots = var_base + loop slot count + vi). The old
    // road's set always empty, zero rewriting. Sync station args (census old allocs now
    // swapped to slot pointers; same for arm/loop stations - the exclusion gate already
    // guarantees those stay empty, syncing defensively). Position: after
    // params-take-frame (appends don't interfere, fetch live per item).
    if (survey.straight_allocs.items.len > 0) {
        var walker = RefWalker{ .sema = sema };
        const loop_var_count: u32 = if (survey.loop_site) |*loop_site| @as(u32, @intCast(loop_site.alloc_tys.items.len)) else 0;
        for (survey.straight_allocs.items, 0..) |alloc_def, alloc_idx| {
            const var_field_idx: u32 = var_base + loop_var_count + @as(u32, @intCast(alloc_idx));
            // Slot pointer types = `*T` (pointee synthesized via singleMutPtr; isomorphic
            // with loop blocks).
            const var_ty = survey.straight_tys.items[alloc_idx];
            const var_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(var_ty)).toIntern());
            const field_ptr = try writer.appendFieldPtr(var_ptr_ref, casted_idx.toRef(), var_field_idx);
            try z_main.append(gpa, field_ptr);
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |cursor| {
                const user: Air.Inst.Index = @enumFromInt(cursor);
                if (user == alloc_def) continue;
                const outcome = try walker.visit(user, .{
                    .replace = .{ .old = alloc_def, .new = field_ptr.toRef() },
                });
                if (!outcome.ok) return false;
            }
            for (survey.sites.items) |*site| {
                for (site.args.items) |*arg_slot| {
                    if (arg_slot.toIndexAllowNone()) |inst_idx| {
                        if (inst_idx == alloc_def) arg_slot.* = field_ptr.toRef();
                    }
                }
            }
            for (survey.arm_sites.items) |*arm_site| {
                for (arm_site.args.items) |*arg_slot| {
                    if (arg_slot.toIndexAllowNone()) |inst_idx| {
                        if (inst_idx == alloc_def) arg_slot.* = field_ptr.toRef();
                    }
                }
            }
            if (survey.loop_site) |*loop_site| {
                for (loop_site.args.items) |*arg_slot| {
                    if (arg_slot.toIndexAllowNone()) |inst_idx| {
                        if (inst_idx == alloc_def) arg_slot.* = field_ptr.toRef();
                    }
                }
            }
        }
    }
    // Deferred dbg family (see the passthrough loop): the operand remaps (arg -> prologue
    // load, alloc -> slot pointer) are done and their targets are already appended, so the
    // decorations land after the prologue and before the segment bodies. Attached ones
    // travel with their container; z_task sources dropped (no fixed attach point).
    for (survey.owned_main_body.items) |inst| {
        switch (tagOf(sema, inst)) {
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {},
            else => continue,
        }
        var attached = false;
        {
            const dbg_operand = dataOf(sema, inst).pl_op.operand;
            if (dbg_operand.toIndexAllowNone()) |operand_idx| {
                for (survey.z_task_defs.items) |z_task_def| if (z_task_def == operand_idx) {
                    attached = true;
                    break;
                };
            }
        }
        if (!attached) for (survey.pre_code.items) |member| if (member == inst) {
            attached = true;
            break;
        };
        if (!attached) {
            for (survey.segments.items) |segment| {
                for (segment.items) |member| if (member == inst) {
                    attached = true;
                    break;
                };
                if (attached) break;
            }
        }
        if (!attached) try z_main.append(gpa, inst);
    }
    // dispatch (dispatch_ids=[0,resume1=1,EXIT=2,DONE=3], numbering isomorphic with leaf) + first
    // label. D arm shape: dispatch uses a fresh derivation (pc_ptr orphaned, invisible;
    // first entry / re-drives all read the frame's true value).
    const disp_pc_ptr: Air.Inst.Ref = if (survey.arm_sites.items.len == 0) pc_ptr_idx.toRef() else blk: {
        const done_pc_field = try writer.appendFieldPtr(u32_ptr_ref, casted_idx.toRef(), z_frame_field_pc);
        try z_main.append(gpa, done_pc_field);
        break :blk done_pc_field.toRef();
    };
    // dispatch table = [0, resume 1..N, EXIT, DONE] (resume id = k; numbering
    // isomorphic with leaf, degenerating to a straight single station when N = 1).
    // In-arm shape N = arm site count (2), resume id = arm order + 1 (then = 1,
    // else = 2); unified resume numbering (arm resume ids 1..2 first, tail station ids
    // 3.. after; plain-arm / straight degenerate identically). Loop single station
    // (N = 1 fixed; resume 1 lands inside the suspend arm, see assembly). cond-bit
    // consumption loop twin stations (cond station id 1 + body station id 2, each
    // storing pc). switch containers N = arm count (each arm resume id = arm order +
    // 1, resume pc lands in the actually-executed arm).
    const loop_station_count: usize = if (survey.loop_site) |*body_loop_site| (if (body_loop_site.cond_site) 2 else 1) else 0;
    const switch_station_count: usize = if (survey.switch_site) |*switch_site| switch_site.arm_count else 0;
    const z_station_count: u32 = @intCast(survey.sites.items.len + survey.arm_sites.items.len + loop_station_count + switch_station_count);
    {
        for (0..z_station_count + 3) |i| try dispatch_ids.append(gpa, @intCast(i));
        // Arm shape: setup entries enter the table (direct-jump targets must be listed;
        // pc never takes setup entries; JOIN (arm-done -> tail join point) enters the table
        // too - emission-time snapshot, subset coverage is legal, see appendZIndirectBr).
        if (survey.arm_sites.items.len > 0) try dispatch_ids.appendSlice(gpa, &.{ z_station_count + 3, z_station_count + 4 });
        // flat straight: S_k = N+3+k enters the table (arm-number range free for reuse
        // when arms==0; pc never takes S, direct-jump targets must be listed,
        // appendZIndirectBr snapshot coverage is legal).
        if (survey.arm_sites.items.len == 0 and !survey.has_sink_station and survey.sites.items.len > 0) {
            for (0..survey.sites.items.len) |site_idx|
                try dispatch_ids.append(gpa, z_station_count + 3 + @as(u32, @intCast(site_idx)));
            // S_END (=N+3+N) enters the table (last-station segments + result_store
            // segment, direct-jump target).
            try dispatch_ids.append(gpa, z_station_count + 3 + @as(u32, @intCast(survey.sites.items.len)));
        }
        if (survey.has_join_station) try dispatch_ids.append(gpa, z_station_count + 5);
        // Jump labels enter the table (S_pre_j = N+5+j, RSEL = N+5+pre_station_count, SINK = N+6+pre_station_count;
        // sink and join are disjoint, N+5 reuse conflict-free; all three are direct-jump
        // targets, pc never takes them).
        if (survey.has_sink_station) {
            for (0..survey.pre_station_count) |pre_station_idx|
                try dispatch_ids.append(gpa, z_station_count + 5 + @as(u32, @intCast(pre_station_idx)));
            try dispatch_ids.appendSlice(gpa, &.{
                z_station_count + 5 + @as(u32, @intCast(survey.pre_station_count)), z_station_count + 6 + @as(u32, @intCast(survey.pre_station_count)),
            });
        }
    }
    const z_exit_id: u32 = z_station_count + 1;
    const z_done_id: u32 = z_station_count + 2;
    // JOIN id (arm-done -> tail join point; direct-jump target, pc never takes it;
    // derived from N+5, no magic values).
    const z_join_id: u32 = z_station_count + 5;
    // dispatch_ids (sink-shape jump labels; statically referenced means used, see runtime branches
    // below; pc never takes them).
    const z_resume_select_id: u32 = z_station_count + 5 + @as(u32, @intCast(survey.pre_station_count)); // R_sel entry
    const z_sink_id: u32 = z_station_count + 6 + @as(u32, @intCast(survey.pre_station_count)); // arm-done join point
    const dispatch = try emitEntryDispatch(
        writer,
        disp_pc_ptr,
        base_idx.toRef(),
        u32_ref,
        usize_ref,
        dispatch_ids.items,
    );
    const z_base_addr = try writer.appendZLabelAddr(0, usize_ref);
    _ = z_base_addr;
    try z_main.appendSlice(gpa, &.{
        dispatch.pc_idx, dispatch.pc_wide_idx, dispatch.jump_target_idx, dispatch.dispatch_idx,
    });
    try z_main.append(gpa, try writer.appendZLabel(0));
    // Expansion CONT label base (starts after S_END; static jumps never enter the dispatch
    // dispatch_ids table; arm shapes zero-use zero-overhead).
    const z_cont_base: u32 = z_station_count + 3 + @as(u32, @intCast(survey.sites.items.len)) + 1;
    z_cont_id.* = z_cont_base;
    ctx.* = PlantCtx{
        .pt = pt,
        .sema = sema,
        .writer = writer,
        .func_index = func_index,
        .result_ty = survey.result_ty,
        .task_ty = survey.task_ty,
        .user_count = survey.user_count,
        .z_main = z_main,
        .owned_main_body = survey.owned_main_body.items,
        .pre_code = survey.pre_code.items,
        .task_arg_idx = task_arg_idx,
        .result_arg = survey.result_arg,
        .frame_arg = frame_arg,
        .z_ret = survey.z_ret,
        .casted_idx = casted_idx,
        .pc_ptr_idx = pc_ptr_idx,
        .base_idx = base_idx,
        .frame_ptr_ref = frame_ptr_ref,
        .refs = base_refs,
        .result_ptr = result_ptr_ref,
        .child_slot = child_slot,
        .max_child_ty = survey.max_child_ty,
        .spill_base = spill_base,
        .cross_base = cross_base,
        .dispatch_ids = dispatch_ids,
        .frame_ty = frame_ty,
        .survey = survey,
        .frame_aref = frame_aref,
        .z_station_count = z_station_count,
        .z_exit_id = z_exit_id,
        .z_done_id = z_done_id,
        .z_cont_id = z_cont_id,
        // Assigned by plantFrontAssemble before any read (switch/loop lowering never
        // reads them; the flat/tail code reads them after it returns). Explicit
        // undefined marks deferred fields, see the PlantCtx comment.
        .z_yield_ret = undefined,
        .prefix = undefined,
        .is_flat_line = undefined, // Deferred snapshot (assigned by plantFrontAssemble).
        .carrier_frame = carrier_frame,
        .carrier_task = carrier_task,
        .carrier_result = carrier_result,
        .z_join_id = z_join_id,
        .z_resume_select_id = z_resume_select_id,
        .z_sink_id = z_sink_id,
    };
    return true;
}

/// Frame slot index of a spill registration (position in spill_values); null when the
/// value was never registered.
fn spillIndexOf(survey: *const PlantSurvey, value: Air.Inst.Index) ?usize {
    for (survey.spill_values.items, 0..) |spill_value, spill_idx|
        if (spill_value == value) return spill_idx;
    return null;
}

/// Arm/straight prologue + main trunk + flat-shape classification for compositor
/// lowering. Slim signature: everything arrives via ctx (storage borrowed, products
/// filled); survey stays a pointer like in plantPrepare. The header unwraps working
/// names (writer/z_main/z_cont_id are pointers). Exits as ?bool: null = proceed to
/// switch/loop lowering; true = join/sink-free shape completed to twin tails here
/// (plant complete); false = early-exit gate reject.
fn plantFrontAssemble(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
    survey: *PlantSurvey,
    ctx: *PlantCtx,
) Zcu.SemaError!?bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const writer = ctx.writer;
    const z_main = ctx.z_main;
    // Arm-shape true pre-segments land in the entry (pre-tail pure segments go to JOIN);
    // straight-shape pre_code is the true pre-segment. Straight-shape pre_code
    // expands per expansion point in the segment flow (emitSegFlow); arm-shape pre_segment_code has
    // no expansion (gate). switch: pre_code = post-container tail code (with load/ret),
    // never entering the prologue - lowerCompSwitch emits tail-code handling uniformly
    // (post-block semantics: linear execution after done exits the block; resume goes
    // straight to in-arm R, never passing here).
    if (survey.arm_sites.items.len > 0) {
        try z_main.appendSlice(gpa, survey.pre_segment_code.items);
    } else if (survey.switch_site == null) {
        try emitSegFlow(pt, sema, ctx, survey.pre_code.items);
    } // Pre-segments run once on first entry (pure; resume skips via dispatch)
    // Val-spill: pre-segment stores (once on first entry, frame persistent; slot =
    // spill_base + registration order; join naturally no-op - pre_seg = pre_segment_code holds
    // only line numbers, spill vals never hit; pre-tail pure-segment stores go to JOIN).
    // Arm shapes follow the pre-segment partition (pre-tail pure-segment stores go
    // to JOIN; pure-shape registration always empty).
    const pre_seg: []const Air.Inst.Index = if (survey.arm_sites.items.len > 0)
        survey.pre_segment_code.items
        else
        survey.pre_code.items;
    for (survey.spill_values.items, 0..) |spill_val, spill_idx| {
        var in_pre = false;
        for (pre_seg) |member| if (member == spill_val) {
            in_pre = true;
            break;
        };
        if (!in_pre) continue;
        const type_view = airViewOf(sema);
        const spill_ty = type_view.typeOf(spill_val.toRef(), ip);
        const store_slot_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
            ctx.casted_idx.toRef(),
            spillSlot(ctx.spill_base, spill_idx),
        );
        const store_slot_store = try writer.appendStore(store_slot_ptr.toRef(), spill_val.toRef());
        try z_main.appendSlice(gpa, &.{ store_slot_ptr, store_slot_store });
    }
    // Unified model (frame-carrier): Sema cond only routes (R_sel: both arms first write
    // carriers then jump straight to this station's setup entry; both arms divergent,
    // self-closed, zero mirror death; no stations, no br, no block); both-arm stations
    // land in main-road straight segments (Sk labeled + setup on first entry + R labeled +
    // re-derive + call + cmp + cond {then:[store pc jump EXIT] else:[Ra-dup jump DONE]});
    // post-segments copied per arm into Ra-dup. Invariants: SSA never crosses cond -
    // cross-segment values (frame/task/result) travel frame slots, everything freshly
    // derived inside segments; the else arm transitively consumes all post-live (%18 via
    // the Ra-dup result chain). resume id = arm order + 1 (then = 1, else = 2);
    // setup entries = N+3/N+4 (first-entry direct jump); EXIT/DONE sit at N+1/N+2.
    // R_sel unlabeled (first
    // entry arrives by fallthrough, re-drives pass over). JOIN = N+5 (arm-done -> tail
    // join point, direct-jump target, enters the dispatch_ids table, pc never takes it); EXIT/DONE
    // sit at N+1/N+2. Gate section admits void children plus delivery arms (child result
    // type equal to the result type, the child writes into the result location).
    // Diagnostics (always
    // runs before the rewrite point; a missing premit means task/actor/result/param
    // sections silently false).
    if (survey.arm_sites.items.len > 0) {
        const z_yield_ret = try writer.appendRet(ctx.refs.yielded_ref);
        const cond_owner_inst = survey.arm_sites.items[0].owner;
        const cond_extra = blk: {
            const cond_air = airViewOf(sema);
            break :blk cond_air.extraData(
                Air.CondBr,
                dataOf(sema, cond_owner_inst).pl_op.payload,
            );
        };
        const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
        const else_body = borrowBody(
            sema,
            cond_extra.end + cond_extra.data.then_body_len,
            cond_extra.data.else_body_len,
        );
        // Detach owned (addExtra inside the loop below may reallocate extra, borrowed
        // slices would dangle).
        var then_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer then_owned.deinit(gpa);
        var else_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer else_owned.deinit(gpa);
        try then_owned.appendSlice(gpa, then_body.get());
        try else_owned.appendSlice(gpa, else_body.get());
        // D flat: condbr reaches the arms directly, so R_sel keeps no arms; both arms +
        // main-road section buffers emit in arm-index order (zero cond,
        // free order).
        var segment_buffers: [2]std.ArrayListUnmanaged(Air.Inst.Index) = .{ .empty, .empty };
        defer {
            for (segment_buffers[0..]) |*seg_buf| seg_buf.deinit(gpa);
        }
        const z_then_section_id: u32 = ctx.z_station_count + 3;
        const z_else_section_id: u32 = ctx.z_station_count + 4;
        for (survey.arm_sites.items, 0..) |arm_site, arm_idx| {
            const resume_id: u32 = @intCast(arm_idx + 1);
            // D flat: R_sel arms deleted (condbr reaches directly; Sema arm-prefix line
            // numbers orphaned, zero semantics).
            const section_id: u32 = if (arm_site.then_arm) z_then_section_id else z_else_section_id;
            // Rk main-road section (isomorphic with the straight main trunk; Sk labeled +
            // setup once on first entry, re-derived after the R label).
            var segment = &segment_buffers[arm_idx];
            try segment.append(gpa, try writer.appendZLabel(section_id));
            // Fresh in-segment frame pointer (slot-loaded; SSA never crosses segments. R
            // passes over setup, re-derived below. D flat: in-segment frame chain hangs %18
            // directly (zero cond, flat sharing legal, isomorphic with leaf).
            const frame_carrier_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(ctx.refs.anyopaque_ptr_ty)).toIntern()),
                ctx.casted_idx.toRef(),
                ctx.carrier_frame,
            );
            const frame_any = try writer.appendLoad(ctx.refs.anyopaque_ptr_ref, frame_carrier_ptr.toRef());
            const frame = try writer.appendBitcast(ctx.frame_ptr_ref, frame_any.toRef());
            try segment.appendSlice(gpa, &.{ frame_carrier_ptr, frame_any, frame });
            // setup (once on first entry; R re-entry passes over setup, child frame
            // persistent - isomorphic with straight resume head). D: child-frame derivation hangs
            // on the in-segment fresh f (no prologue sharing, SSA never crosses segments).
            const child_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(survey.max_child_ty)).toIntern()),
                frame.toRef(),
                ctx.child_slot,
            );
            const child_typed = try writer.appendBitcast(
                Air.internedToRef((try pt.singleMutPtrType(arm_site.child_ty)).toIntern()),
                child_ptr.toRef(),
            );
            const child_pc_ptr = try writer.appendFieldPtr(ctx.refs.u32_ptr_ref, child_typed.toRef(), z_frame_field_pc);
            const child_pc_store = try writer.appendStore(child_pc_ptr.toRef(), ctx.refs.zero_u32);
            try segment.appendSlice(gpa, &.{ child_ptr, child_typed, child_pc_ptr, child_pc_store });
            for (arm_site.args.items, 0..) |arg_ref, j| {
                const param_ty = Type.fromInterned(arm_site.ptypes.items[j]);
                // .arg args freshly loaded inside the segment (params frame slots
                // resident, caller already stored; constants used directly; SSA never crosses
                // segments).
                const arg_value: Air.Inst.Ref = blk: {
                    const arg_idx = arg_ref.toIndexAllowNone() orelse break :blk arg_ref;
                    if (tagOf(sema, arg_idx) != .arg) break :blk arg_ref;
                    const arg_ptr = try writer.appendFieldPtr(
                        Air.internedToRef((try pt.singleMutPtrType(param_ty)).toIntern()),
                        frame.toRef(),
                        @intCast(1 + j),
                    );
                    const arg_load = try writer.appendLoad(Air.internedToRef(param_ty.toIntern()), arg_ptr.toRef());
                    try segment.appendSlice(gpa, &.{ arg_ptr, arg_load });
                    break :blk arg_load.toRef();
                };
                const param_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(param_ty)).toIntern()),
                    child_typed.toRef(),
                    @intCast(1 + j),
                );
                const store = try writer.appendStore(param_ptr.toRef(), arg_value);
                try segment.appendSlice(gpa, &.{ param_ptr, store });
            }
            // R labeled + re-derived + call + cmp + cond (isomorphic with straight; the gate
            // section guarantees void children, res always null). D: R passes over setup;
            // frame/task all freshly re-derived (slot-loaded; SSA never crosses segments).
            try segment.append(gpa, try writer.appendZLabel(resume_id));
            // D flat: hangs %18 directly (zero cond, flat sharing legal).
            const resume_frame_carrier_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(ctx.refs.anyopaque_ptr_ty)).toIntern()),
                ctx.casted_idx.toRef(),
                ctx.carrier_frame,
            );
            const resume_frame_any = try writer.appendLoad(ctx.refs.anyopaque_ptr_ref, resume_frame_carrier_ptr.toRef());
            const resume_frame = try writer.appendBitcast(ctx.frame_ptr_ref, resume_frame_any.toRef());
            try segment.appendSlice(gpa, &.{ resume_frame_carrier_ptr, resume_frame_any, resume_frame });
            const resume_child_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(survey.max_child_ty)).toIntern()),
                resume_frame.toRef(),
                ctx.child_slot,
            );
            const resume_child_typed = try writer.appendBitcast(
                Air.internedToRef((try pt.singleMutPtrType(arm_site.child_ty)).toIntern()),
                resume_child_ptr.toRef(),
            );
            try segment.appendSlice(gpa, &.{ resume_child_ptr, resume_child_typed });
            const child_any = try writer.appendBitcast(ctx.refs.anyopaque_ptr_ref, resume_child_typed.toRef());
            try segment.append(gpa, child_any);
            // Task fresh inside the segment (slot-loaded; first-entry values read old
            // values through carriers, drive-invariant). D flat: hangs %18 directly (zero
            // cond, flat sharing legal).
            const task_carrier_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(ctx.refs.anyopaque_ptr_ty)).toIntern()),
                ctx.casted_idx.toRef(),
                ctx.carrier_task,
            );
            const task_any = try writer.appendLoad(ctx.refs.anyopaque_ptr_ref, task_carrier_ptr.toRef());
            const child_task = try writer.appendBitcast(
                Air.internedToRef((try pt.singleMutPtrType(survey.task_ty)).toIntern()),
                task_any.toRef(),
            );
            try segment.appendSlice(gpa, &.{ task_carrier_ptr, task_any, child_task });
            // Delivery arms (the arm returns the station result, admission guarantees the
            // child result type equals the result type) hand the child the function result
            // location, so completion writes the value the done road returns, and the
            // constant store below is skipped for them. Void-child arms keep the null result
            // (the gate guarantees void children there) and still deliver the constant.
            var delivery_res: Air.Inst.Ref = ctx.refs.null_opt;
            var dup_result: ?Air.Inst.Ref = null;
            if (arm_site.delivers) {
                const delivery_field = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(ctx.refs.opt_anyopaque_ty)).toIntern()),
                    resume_frame.toRef(),
                    ctx.carrier_result,
                );
                const delivery_load = try writer.appendLoad(ctx.refs.opt_anyopaque_ref, delivery_field.toRef());
                const delivery_payload = try writer.appendOptionalPayload(
                    ctx.refs.anyopaque_ptr_ref,
                    delivery_load.toRef(),
                );
                const delivery_cast = try writer.appendBitcast(
                    Air.internedToRef((try pt.singleMutPtrType(survey.result_ty)).toIntern()),
                    delivery_payload.toRef(),
                );
                try segment.appendSlice(gpa, &.{ delivery_field, delivery_load, delivery_payload, delivery_cast });
                dup_result = delivery_cast.toRef();
                const delivery_opt = try writer.appendWrapOptional(
                    ctx.refs.opt_anyopaque_ref,
                    delivery_payload.toRef(),
                );
                try segment.append(gpa, delivery_opt);
                delivery_res = delivery_opt.toRef();
            }
            var resume_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
            defer resume_args.deinit(gpa);
            try resume_args.appendSlice(gpa, arm_site.args.items);
            const call = try compChildCall(
            pt, sema, writer, arm_site.callee_ref, resume_args.items,
            child_task.toRef(), child_any.toRef(), delivery_res,
        );
            try segment.append(gpa, call);
            const cmp = try writer.appendCmpEq(call.toRef(), ctx.refs.yielded_ref);
            try segment.append(gpa, cmp);
            // Suspends store pc into the main frame (root = casted main frame;
            // child-frame resume_child_typed banned - a child frame's field0 is the child pc; writing
            // the wrong frame pins the main pc at 0 and every drive re-runs setup; freshly
            // derived per suspend point.
            const z_pc_field_ptr = try writer.appendFieldPtr(
                ctx.refs.u32_ptr_ref,
                ctx.casted_idx.toRef(),
                z_frame_field_pc,
            );
            const z_resume_addr = try writer.appendZLabelAddr(resume_id, ctx.refs.usize_ref);
            const z_base_addr = try writer.appendZLabelAddr(0, ctx.refs.usize_ref);
            const z_pc_offset = try writer.appendSub(z_resume_addr.toRef(), z_base_addr.toRef());
            const z_pc_offset32 = try writer.appendTrunc(ctx.refs.u32_ref, z_pc_offset.toRef());
            const z_pc_store = try writer.appendStore(z_pc_field_ptr.toRef(), z_pc_offset32.toRef());
            // D flat: suspends store pc (unconditionally; done-road pc residue read by
            // nobody). exit address-taking is dead (no consumers after condbr-ization),
            // never synthesized.
            try segment.appendSlice(gpa, &.{ z_pc_field_ptr, z_resume_addr, z_base_addr, z_pc_offset, z_pc_offset32, z_pc_store });
            // D flat dup: result-chain derivation (hangs seg_f2 directly; zero cond, flat
            // sharing legal; void has no rchain). Delivery arms derived the same chain
            // ahead of the call and handed it to the child, so this keeps their value.
            if (survey.result_ty.toIntern() != .void_type and !arm_site.delivers) {
                // D flat: hangs resume_frame directly (in-segment flat sharing legal).
                const result_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(ctx.refs.opt_anyopaque_ty)).toIntern()),
                    resume_frame.toRef(),
                    ctx.carrier_result,
                );
                const result_load = try writer.appendLoad(ctx.refs.opt_anyopaque_ref, result_ptr.toRef());
                const result_payload = try writer.appendOptionalPayload(ctx.refs.anyopaque_ptr_ref, result_load.toRef());
                const result_cast = try writer.appendBitcast(
                    Air.internedToRef((try pt.singleMutPtrType(survey.result_ty)).toIntern()),
                    result_payload.toRef(),
                );
                try segment.appendSlice(gpa, &.{ result_ptr, result_load, result_payload, result_cast });
                dup_result = result_cast.toRef();
            }
            // D flat: pre_tail_code cloning deleted (Sema has no tail stores; results delivered
            // flat via result_store; the partition gate keeps checking). D result delivery
            // (flat unconditional; nobody reads on the yield road; void has none; the gate
            // guarantees constant z_ret).
            if (survey.z_ret_value) |ret_value| blk: {
                if (arm_site.delivers) break :blk;
                // The gate guarantees non-void (non-null z_ret_value means non-void).
                const store = try writer.appendStore(dup_result orelse gateFail("non-void dup requires the result slot"), ret_value);
                try segment.append(gpa, store);
            }
            // Inner staticized (cmp -> EXIT/END; END = JOIN/SINK/DONE statically known;
            // select + address-take + indirectbr retired).
            const z_end_id: u32 = if (survey.has_join_station) ctx.z_join_id
                else if (survey.has_sink_station) ctx.z_sink_id else ctx.z_done_id;
            const z_cond_jump = try writer.appendZCondBr(cmp.toRef(), ctx.z_exit_id, z_end_id);
            try segment.appendSlice(gpa, &.{z_cond_jump});
        }
        // Site-less arm section: the arm without a station is the road that skips the
        // station and carries on with the container tail, so its section writes the tail
        // ret value (admission guarantees the tail ret is a constant for this shape) into
        // the result location and then leaves through DONE like every other arm road.
        if (survey.arm_sites.items.len == 1) {
            const site_then = survey.arm_sites.items[0].then_arm;
            const tail_section_id: u32 = if (site_then) z_else_section_id else z_then_section_id;
            // A void result carries no payload, so the road that skips the station only has to
            // leave through DONE. For every other result the gate promised a constant (this
            // section is admitted for the constant tail shape only), so a null value there is
            // still a gate violation.
            const tail_ret_value: ?Air.Inst.Ref = if (survey.result_ty.toIntern() == .void_type)
                null
            else
                survey.z_ret_value orelse gateFail("site-less arm requires the tail ret constant");
            var tail_segment = &segment_buffers[0];
            try tail_segment.append(gpa, try writer.appendZLabel(tail_section_id));
            if (tail_ret_value) |ret_value| {
                const tail_frame_carrier_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(ctx.refs.anyopaque_ptr_ty)).toIntern()),
                    ctx.casted_idx.toRef(),
                    ctx.carrier_frame,
                );
                const tail_frame_any = try writer.appendLoad(ctx.refs.anyopaque_ptr_ref, tail_frame_carrier_ptr.toRef());
                const tail_frame = try writer.appendBitcast(ctx.frame_ptr_ref, tail_frame_any.toRef());
                const tail_result_field = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(ctx.refs.opt_anyopaque_ty)).toIntern()),
                    tail_frame.toRef(),
                    ctx.carrier_result,
                );
                const tail_result_load = try writer.appendLoad(ctx.refs.opt_anyopaque_ref, tail_result_field.toRef());
                const tail_result_payload = try writer.appendOptionalPayload(
                    ctx.refs.anyopaque_ptr_ref,
                    tail_result_load.toRef(),
                );
                const tail_result_cast = try writer.appendBitcast(
                    Air.internedToRef((try pt.singleMutPtrType(survey.result_ty)).toIntern()),
                    tail_result_payload.toRef(),
                );
                const tail_store = try writer.appendStore(tail_result_cast.toRef(), ret_value);
                const tail_jump = try writer.appendZBr(ctx.z_done_id);
                try tail_segment.appendSlice(gpa, &.{
                    tail_frame_carrier_ptr, tail_frame_any, tail_frame, tail_result_field,
                    tail_result_load,  tail_result_payload, tail_result_cast, tail_store, tail_jump,
                });
            } else {
                try tail_segment.append(gpa, try writer.appendZBr(ctx.z_done_id));
            }
        }
        // Assembly: prologue + dispatch + carriers (stored once flat) + R_sel condbr
        // direct -> the two main-road resume sections -> twin tails. Sema cond/wrap referenced no
        // more (line-number orphans; arm-tail br dropped too). Zero cond: static direct
        // jumps + entry dynamic dispatch.
        const co_cond: Air.Inst.Ref = dataOf(sema, cond_owner_inst).pl_op.operand;
        // Carriers stored once (flat first entry must pass; re-drives pass over, reaching
        // R straight via dispatch, reading old values).
        const carrier_frame_ref = try writer.appendBitcast(ctx.frame_ptr_ref, ctx.frame_aref);
        const carrier_frame_field = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(ctx.refs.anyopaque_ptr_ty)).toIntern()),
            carrier_frame_ref.toRef(),
            ctx.carrier_frame,
        );
        const carrier_frame_store = try writer.appendStore(carrier_frame_field.toRef(), ctx.frame_aref);
        const carrier_task_field = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(ctx.refs.anyopaque_ptr_ty)).toIntern()),
            carrier_frame_ref.toRef(),
            ctx.carrier_task,
        );
        const carrier_task_store = try writer.appendStore(carrier_task_field.toRef(), ctx.task_arg_idx.toRef());
        try z_main.appendSlice(gpa, &.{ carrier_frame_ref, carrier_frame_field, carrier_frame_store, carrier_task_field, carrier_task_store });
        if (survey.result_ty.toIntern() != .void_type) {
            const carrier_result_field = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(ctx.refs.opt_anyopaque_ty)).toIntern()),
                carrier_frame_ref.toRef(),
                ctx.carrier_result,
            );
            // The prepare gate rejects non-void shapes missing result_arg (hidden triple).
            const carrier_result_store = try writer.appendStore(carrier_result_field.toRef(), (survey.result_arg orelse gateFail("non-void shape requires the result arg")).toRef());
            try z_main.appendSlice(gpa, &.{ carrier_result_field, carrier_result_store });
        }
        // pre-chain (entry-zone flat straight chain: cond-drivers evaluate first, results
        // written straight into frame spill slots; setup once on first entry (resume passes
        // over via R_pre); done falls straight into the next setup / RSEL; zero cond, all
        // flat).
        if (survey.has_sink_station) {
            // The gate already registered sites[0].marker (same source as the sink chain
            // below), so absence means a gate bug -> fail-fast, no silent miscompiles.
            const marker_spill_idx = spillIndexOf(survey, survey.sites.items[0].marker) orelse gateFail("sites[0] marker must be registered");
            // (sites[0].marker is surveyed, same source as the sink chain below)
            const tail_count: usize = survey.sites.items.len - survey.pre_station_count;
            for (survey.sites.items[0..survey.pre_station_count], 0..) |site, site_idx| {
                const pre_resume_id: u32 = @as(u32, @intCast(survey.arm_sites.items.len)) +
                    @as(u32, @intCast(tail_count)) + @as(u32, @intCast(site_idx)) + 1;
                const setup_entry_id: u32 = ctx.z_station_count + 5 + @as(u32, @intCast(site_idx));
                try z_main.append(gpa, try writer.appendZLabel(setup_entry_id));
                // setup (once on first entry; child pc=0 + args; .arg / constants
                // guaranteed by the gate, entry dominates).
                const pre_child_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(survey.max_child_ty)).toIntern()),
                    ctx.casted_idx.toRef(),
                    ctx.child_slot,
                );
                const pre_child_typed = try writer.appendBitcast(
                    Air.internedToRef((try pt.singleMutPtrType(site.child_ty)).toIntern()),
                    pre_child_ptr.toRef(),
                );
                const pre_child_pc_ptr = try writer.appendFieldPtr(ctx.refs.u32_ptr_ref, pre_child_typed.toRef(), z_frame_field_pc);
                const pre_child_pc_store = try writer.appendStore(pre_child_pc_ptr.toRef(), ctx.refs.zero_u32);
                try z_main.appendSlice(gpa, &.{ pre_child_ptr, pre_child_typed, pre_child_pc_ptr, pre_child_pc_store });
                for (site.args.items, 0..) |pre_arg_ref, pre_arg_idx| {
                    const pre_param_ty = Type.fromInterned(site.ptypes.items[pre_arg_idx]);
                    const pre_param_ptr = try writer.appendFieldPtr(
                        Air.internedToRef((try pt.singleMutPtrType(pre_param_ty)).toIntern()),
                        pre_child_typed.toRef(),
                        @intCast(1 + pre_arg_idx),
                    );
                    const pre_param_store = try writer.appendStore(pre_param_ptr.toRef(), pre_arg_ref);
                    try z_main.appendSlice(gpa, &.{ pre_param_ptr, pre_param_store });
                }
                // R_pre head (label + child pointer re-derived: setup values don't dominate
                // R).
                try z_main.append(gpa, try writer.appendZLabel(pre_resume_id));
                const pre_resume_child_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(survey.max_child_ty)).toIntern()),
                    ctx.casted_idx.toRef(),
                    ctx.child_slot,
                );
                const pre_resume_child_typed = try writer.appendBitcast(
                    Air.internedToRef((try pt.singleMutPtrType(site.child_ty)).toIntern()),
                    pre_resume_child_ptr.toRef(),
                );
                const pre_child_any = try writer.appendBitcast(ctx.refs.anyopaque_ptr_ref, pre_resume_child_typed.toRef());
                // site_res slot-direct (*R -> *anyopaque -> wrap; child results written
                // straight into frame slots, zero alloc).
                const pre_result_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(site.child_r_ty)).toIntern()),
                    ctx.casted_idx.toRef(),
                    spillSlot(ctx.spill_base, marker_spill_idx),
                );
                const pre_result_any = try writer.appendBitcast(ctx.refs.anyopaque_ptr_ref, pre_result_ptr.toRef());
                const pre_result_opt = try writer.appendWrapOptional(ctx.refs.opt_anyopaque_ref, pre_result_any.toRef());
                try z_main.appendSlice(gpa, &.{ pre_resume_child_ptr, pre_resume_child_typed, pre_child_any, pre_result_ptr, pre_result_any, pre_result_opt });
                const pre_call = try compChildCall(
                    pt, sema, writer, site.callee_ref, site.args.items,
                    ctx.task_arg_idx.toRef(), pre_child_any.toRef(), pre_result_opt.toRef(),
                );
                const pre_cmp = try writer.appendCmpEq(pre_call.toRef(), ctx.refs.yielded_ref);
                try z_main.appendSlice(gpa, &.{ pre_call, pre_cmp });
                // Suspends store pc (unconditional flat; fresh field, main-frame root;
                // done-road residue read by nobody).
                const pre_pc_field = try writer.appendFieldPtr(
                    ctx.refs.u32_ptr_ref,
                    ctx.casted_idx.toRef(),
                    z_frame_field_pc,
                );
                const pre_resume_addr = try writer.appendZLabelAddr(pre_resume_id, ctx.refs.usize_ref);
                const pre_base_addr = try writer.appendZLabelAddr(0, ctx.refs.usize_ref);
                const pre_pc_offset = try writer.appendSub(pre_resume_addr.toRef(), pre_base_addr.toRef());
                const pre_pc_offset32 = try writer.appendTrunc(ctx.refs.u32_ref, pre_pc_offset.toRef());
                const pre_pc_store = try writer.appendStore(pre_pc_field.toRef(), pre_pc_offset32.toRef());
                // pre-chain staticized (cmp -> EXIT / NEXT; NEXT = next setup / RSEL).
                const next_pre_id: u32 = if (site_idx + 1 < survey.pre_station_count)
                    ctx.z_station_count + 5 + @as(u32, @intCast(site_idx + 1))
                    else
                    ctx.z_resume_select_id;
                const pre_jump = try writer.appendZCondBr(pre_cmp.toRef(), ctx.z_exit_id, next_pre_id);
                try z_main.appendSlice(gpa, &.{ pre_pc_field, pre_resume_addr, pre_base_addr, pre_pc_offset, pre_pc_offset32, pre_pc_store, pre_jump });
            }
        }
        // RSEL entry (pre-chain done jump label; plain-arm / join shapes have no such
        // label, untouched).
        if (survey.has_sink_station) try z_main.append(gpa, try writer.appendZLabel(ctx.z_resume_select_id));
        // D R_sel condbr direct (flat zero-mirror zero-tomb). Routing values become frame
        // loads (the cond's original operand = pre marker orphaned; the gate already
        // guarantees co_cond points at the marker).
        const cond_use_ref: Air.Inst.Ref = if (survey.has_sink_station) blk: {
            // Same source as the pre-chain above (the gate already registered it).
            const marker_spill_idx = spillIndexOf(survey, survey.sites.items[0].marker) orelse gateFail("pre-chain marker spill must be registered");
            // (same source as the pre-chain above)
            const route_field_ptr = try writer.appendFieldPtr(
                Air.internedToRef(
                    (try pt.singleMutPtrType(survey.sites.items[0].child_r_ty)).toIntern(),
                    ),
                ctx.casted_idx.toRef(),
                spillSlot(ctx.spill_base, marker_spill_idx),
            );
            const route_load = try writer.appendLoad(
                Air.internedToRef(survey.sites.items[0].child_r_ty.toIntern()),
                route_field_ptr.toRef(),
            );
            try z_main.appendSlice(gpa, &.{ route_field_ptr, route_load });
            break :blk route_load.toRef();
        } else co_cond;
        // RSEL routing staticized (cond -> setup entries).
        const rs_jump = try writer.appendZCondBr(cond_use_ref, z_then_section_id, z_else_section_id);
        try z_main.appendSlice(gpa, &.{rs_jump});
        try z_main.appendSlice(gpa, segment_buffers[0].items);
        try z_main.appendSlice(gpa, segment_buffers[1].items);
        // Join shape skips the plain-arm tail (DONE/EXIT twin tails seal back to the
        // tail main trunk; falls straight into the sites loop). Sink skips the same
        // (SINK + sites loop after).
        if (!survey.has_join_station and !survey.has_sink_station) {
            // No shared Ra: each done road carries its Ra-dup to DONE (results already
            // stored by Sema; the tail ret is dead). No tail jumps either: each station's
            // select already reaches DONE directly, and sections end with indirectbr - a
            // kept jump would land after a terminator (LLVM reports Invalid instruction
            // with no BB).
            const z_done_label = try writer.appendZLabel(ctx.z_done_id);
            const z_done_ret = try writer.appendRet(ctx.refs.done_ref);
            const z_exit_label = try writer.appendZLabel(ctx.z_exit_id);
            try z_main.appendSlice(gpa, &.{ z_done_label, z_done_ret, z_exit_label, z_yield_ret });
            try writer.setMainBody(z_main.items);
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                zcu.frame_ty_of.put(gpa, func_index, ctx.frame_ty.toIntern()) catch {};
                const owner_nav = ip.indexToKey(func_index).func.owner_nav;
                zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(owner_nav)), ctx.frame_ty.toIntern()) catch {};
            }
            log.debug("comp {} lowered: plant-arm", .{func_index});
            return true;
        }
    }
    // Emit the main trunk (assembled inside-out; isomorphic with leaf nested splice
    // right-nested cond, no join labels). prefix[k] = [setup_k, resume_k head]; k=0 prefixes
    // land in the main body (first-entry fallthrough), k>0 nest in else[k-1]. else_k =
    // segments[k] + (last station: [result_store?] + jump DONE; non-last: prefix[k+1] +
    // cond[k+1]).
    ctx.z_yield_ret = try writer.appendRet(ctx.refs.yielded_ref);
    // Read tail ret operands live (rewrite-time marker remap may have rewritten ret
    // operands; live reads keep result_store on the same key).
    // JOIN label: arm-done join point; pre-tail pure segments execute once (first entry
    // arrives via arms; resume goes straight to tail R, past).
    if (survey.has_join_station) {
        try z_main.append(gpa, try writer.appendZLabel(ctx.z_join_id));
        try z_main.appendSlice(gpa, survey.pre_tail_code.items);
        // Pre-tail pure-segment spill stores (JOIN stores once, frame persistent).
        for (survey.spill_values.items, 0..) |spill_val, spill_idx| {
            var in_post = false;
            for (survey.pre_tail_code.items) |member| if (member == spill_val) {
                in_post = true;
                break;
            };
            if (!in_post) continue;
            const type_view = airViewOf(sema);
            const spill_ty = type_view.typeOf(spill_val.toRef(), ip);
            const store_slot_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                ctx.casted_idx.toRef(),
                spillSlot(ctx.spill_base, spill_idx),
            );
            const store_slot_store = try writer.appendStore(store_slot_ptr.toRef(), spill_val.toRef());
            try z_main.appendSlice(gpa, &.{ store_slot_ptr, store_slot_store });
        }
    }
    // SINK label: arm-done join point + post code executes once (arrives via arms;
    // resume goes straight to arm R, past) + result_store (non-void R; operands guaranteed
    // constant / defined inside post by the gate, dominance holds).
    if (survey.has_sink_station) {
        try z_main.append(gpa, try writer.appendZLabel(ctx.z_sink_id));
        try z_main.appendSlice(gpa, survey.pre_tail_code.items);
        if (survey.result_ty.toIntern() != .void_type) {
            const ret_operand = dataOf(sema, survey.z_ret).un_op;
            const result_ptr = ctx.result_ptr orelse gateFail("non-void result pointer missing"); // The gate guarantees sites
            // non-empty, already synthesized
            const result_store = try writer.appendStore(result_ptr, ret_operand);
            try z_main.append(gpa, result_store);
        }
        // Static direct jump to DONE.
        const done_jump = try writer.appendZBr(ctx.z_done_id);
        try z_main.appendSlice(gpa, &.{done_jump});
    }
    // Flat straight (arms==0, no sink; sink/join stations keep the main trunk, untouched):
    // outer right-nesting reordered flat. Small in-station conds kept (then divergent /
    // else continuing symmetric shapes, verified); S_k = first-entry setup sections (first
    // station falls in from the prologue, later stations jumped in from else tails;
    // dispatch excludes S, first-entry-once guaranteed by invariant structure); resume
    // sections are the re-entry code (label + re-derive + call + in-station cond; done
    // jumps via else tails to S_{k+1} / DONE).
    const is_flat_line: bool = survey.arm_sites.items.len == 0 and !survey.has_sink_station and
        survey.sites.items.len > 0;
    ctx.is_flat_line = is_flat_line;
    // Early-exit taken only by flat straight lines (arm shapes -> false explicitly
    // rejected, legacy lowering removed, zero mutation). Loop branches and the legacy
    // path are mutually exclusive (loop_site hit means the legacy path fully rejects;
    // see the gate section).
    if (survey.early_exit != null and !is_flat_line) return false;
    // Loop assembly (loop skeleton kept in place + suspend-arm splice; legacy path untouched,
    // parallel branch). Body-shape (body_line) leading materialization: only var
    // frame-slot stores (alloc sourced, once on first entry, frame persistent).
    // dbg_var_ptr rewrite-zone walker already swapped slots (old operands always fresh, no
    // resurrection); fast-path passthrough bans all old references (zassert emission
    // order: old insts not landed in z_main mean dangling, see passthrough above).
    // Non-alloc / non-var-ptr all banned. If dbg attachments must be kept, other shapes
    // stand separately (always dropped now). Switch container assembly (skeleton in place
    // + arm-body station-section splice; mutually exclusive with loop/legacy path, parallel
    // branch).
    return null;
}

/// Cooperative-cancel guard for a done-road (S) segment. Spec section 5.5.4 makes the
/// z_call done case check `t.canceling` before anything else runs, and the S segment is
/// exactly what the done case falls into: its head is therefore the check point, and a
/// pending cancel cuts the whole segment - the segment tail (user code between calls)
/// included. Without this a cancel-driven resume ran the tail first and only met the
/// check on the next station's entry, so effectful tails (counter bumps, global stores)
/// executed after the cancel request (the net timeout/graceful-shutdown regressions).
/// `!cancel` falls through to `cont_id`, which the caller places right behind the guard.
fn plantDoneSegmentGuard(
    pt: Zcu.PerThread,
    sema: *Sema,
    writer: *LowerWriter,
    z_main: *std.ArrayListUnmanaged(Air.Inst.Index),
    ctx: *PlantCtx,
    cont_id: u32,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const bool_ty = Type.fromInterned(.bool_type);
    const bool_ref = Air.internedToRef(bool_ty.toIntern());
    const task_cast = try writer.appendBitcast(
        Air.internedToRef((try pt.singleMutPtrType(ctx.survey.task_ty)).toIntern()),
        ctx.task_arg_idx.toRef(),
    );
    const cancel_ptr = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        task_cast.toRef(),
        z_task_field_canceling,
    );
    const cancel_load = try writer.appendLoad(bool_ref, cancel_ptr.toRef());
    const cancel_jump = try writer.appendZCondBr(cancel_load.toRef(), ctx.z_done_id, cont_id);
    try z_main.appendSlice(gpa, &.{ task_cast, cancel_ptr, cancel_load, cancel_jump });
    try z_main.append(gpa, try writer.appendZLabel(cont_id));
}

/// Cooperative-cancel guard as a nested cond (the else-nest plant's counterpart of
/// plantDoneSegmentGuard; this shape has no S-segment label to jump from, so the check
/// rides a cond_br whose then arm returns `.done` and whose else arm is the whole
/// continuation). Same spec section 5.5.4 contract: the z_call done case checks
/// `t.canceling` before anything else runs, so the segment tail must sit behind the check.
/// `continuation` is copied before the guard chain lands in `out` - callers may pass their
/// own accumulator, and the copy keeps that from overwriting the source mid-build.
fn plantCancelGuard(
    pt: Zcu.PerThread,
    sema: *Sema,
    writer: *LowerWriter,
    ctx: *PlantCtx,
    continuation: []const Air.Inst.Index,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const bool_ty = Type.fromInterned(.bool_type);
    const bool_ref = Air.internedToRef(bool_ty.toIntern());
    const task_cast = try writer.appendBitcast(
        Air.internedToRef((try pt.singleMutPtrType(ctx.survey.task_ty)).toIntern()),
        ctx.task_arg_idx.toRef(),
    );
    const cancel_ptr = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        task_cast.toRef(),
        z_task_field_canceling,
    );
    const cancel_load = try writer.appendLoad(bool_ref, cancel_ptr.toRef());
    const cancel_ret = try writer.appendRet(ctx.refs.done_ref);
    // cancel_ret lives only in the then arm (linear flow bans ret, otherwise later code
    // cut off; def closure: then self-sufficient).
    var guard_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer guard_body.deinit(gpa);
    try guard_body.appendSlice(gpa, continuation);
    try out.appendSlice(gpa, &.{ task_cast, cancel_ptr, cancel_load });
    const guard_extra = try sema.addExtra(Air.CondBr{
        .then_body_len = 1,
        .else_body_len = @intCast(guard_body.items.len),
        .branch_hints = .{},
    });
    try sema.air_extra.ensureUnusedCapacity(gpa, 1 + guard_body.items.len);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{cancel_ret}));
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(guard_body.items));
    const guard_cond = try writer.appendInstIndex(.{ .tag = .cond_br, .data = .{ .pl_op = .{
        .operand = cancel_load.toRef(), .payload = guard_extra,
    } } });
    try out.append(gpa, guard_cond);
}

/// Flat straight-line segment assembly (stations S_k + resume sections + DONE/EXIT
/// twin tails) for compositor lowering. Same slim signature as plantFrontAssemble;
/// header unwraps working names. Single tail return true (no reject gates inside).
fn plantFlatSegments(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
    survey: *PlantSurvey,
    ctx: *PlantCtx,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const writer = ctx.writer;
    const z_main = ctx.z_main;
        const z_section_base: u32 = ctx.z_station_count + 3;
        // early-exit (entry evaluates on first entry: select(cond,DONE,S_1)+jump; on trigger
        // result-store then jump straight to DONE (cond-replay ban redline); re-entry never
        // reaches entry (dispatch pc>=1), first-entry-once natural. Stores unconditional
        // (untriggered roads covered by tail segments, accepted as-is).
        if (survey.early_exit) |early_exit| {
            const exit_frame = try writer.appendBitcast(ctx.frame_ptr_ref, ctx.frame_aref);
            const exit_param_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(early_exit.arg_ty)).toIntern()),
                exit_frame.toRef(),
                early_exit.param_ordinal,
            );
            const exit_load = try writer.appendLoad(Air.internedToRef(early_exit.arg_ty.toIntern()), exit_param_ptr.toRef());
            const exit_cond = if (early_exit.is_not) blk: {
                const early_bool_ty = Type.fromInterned(.bool_type);
                break :blk try writer.appendInstIndex(.{ .tag = .not, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(early_bool_ty.toIntern()), .operand = exit_load.toRef(),
                } } });
            } else exit_load;
            try z_main.appendSlice(gpa, &.{ exit_frame, exit_param_ptr, exit_load });
            if (early_exit.is_not) try z_main.append(gpa, exit_cond);
            if (ctx.result_ptr) |result_ptr| {
                if (early_exit.ret_payload != .void_value) {
                    const result_store = try writer.appendStore(result_ptr, early_exit.ret_payload);
                    try z_main.append(gpa, result_store);
                }
            }
            // Station-tail staticized (econd -> DONE / S_base).
            const exit_jump = try writer.appendZCondBr(exit_cond.toRef(), ctx.z_done_id, z_section_base);
            try z_main.appendSlice(gpa, &.{exit_jump});
        }
        for (survey.sites.items, 0..) |site, site_idx| {
            const site_resume_id: u32 = @intCast(site_idx + 1);
            const section_id: u32 = z_section_base + @as(u32, @intCast(site_idx));
            // S segment: labeled + setup (child pc=0 + args stored; first entry executes in
            // order, re-entry never arrives). S-segment frame freshly derived (prologue
            // values killed by mirror across pre-station conds; in-segment def isolation).
            try z_main.append(gpa, try writer.appendZLabel(section_id));
            {
                const guard_cont_id = ctx.z_cont_id.*;
                ctx.z_cont_id.* += 1;
                try plantDoneSegmentGuard(pt, sema, writer, z_main, ctx, guard_cont_id);
            }
            const seg_frame = try writer.appendBitcast(ctx.frame_ptr_ref, ctx.frame_aref);
            try z_main.append(gpa, seg_frame);
            // Setup-spill fetch moved forward under the S/R split: spill-registered values
            // serving as this station's args fetch from S-segment frame slots (seg_frame),
            // rewriting args; setup stores into the child frame, R calls use frame values
            // throughout (LLVM true dominance; main-trunk setup-spill dominates inside
            // else-arm chains).
            {
                const site_args = &survey.sites.items[site_idx].args;
                for (site_args.items) |*arg_slot| {
                    const arg_idx = arg_slot.*.toIndexAllowNone() orelse continue;
                    const spill_idx = spillIndexOf(survey, arg_idx) orelse continue;
                    const type_view = airViewOf(sema);
                    const spill_ty = type_view.typeOf(arg_slot.*, ip);
                    const setup_slot_ptr = try writer.appendFieldPtr(
                        Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                        seg_frame.toRef(),
                        spillSlot(ctx.spill_base, spill_idx),
                    );
                    const setup_slot_load = try writer.appendLoad(Air.internedToRef(spill_ty.toIntern()), setup_slot_ptr.toRef());
                    try z_main.appendSlice(gpa, &.{ setup_slot_ptr, setup_slot_load });
                    arg_slot.* = setup_slot_load.toRef();
                }
            }
            const flat_child_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(survey.max_child_ty)).toIntern()),
                seg_frame.toRef(),
                ctx.child_slot,
            );
            const flat_child_typed = try writer.appendBitcast(
                Air.internedToRef((try pt.singleMutPtrType(site.child_ty)).toIntern()),
                flat_child_ptr.toRef(),
            );
            const flat_child_pc_ptr = try writer.appendFieldPtr(ctx.refs.u32_ptr_ref, flat_child_typed.toRef(), z_frame_field_pc);
            const flat_child_pc_store = try writer.appendStore(flat_child_pc_ptr.toRef(), ctx.refs.zero_u32);
            try z_main.appendSlice(gpa, &.{ flat_child_ptr, flat_child_typed, flat_child_pc_ptr, flat_child_pc_store });
            for (site.args.items, 0..) |flat_arg_ref, arg_pos| {
                // Immediate-predecessor sources (def in segments[fk-1]) are not stored at setup
                // - their values compute after segments code inside the S segment; referencing
                // here means use-before-def; late stores come after segments code (same slot).
                if (site_idx > 0) {
                    if (flat_arg_ref.toIndexAllowNone()) |arg_idx| {
                        var is_prev_seg = false;
                        for (survey.segments.items[site_idx - 1].items) |member| if (member == arg_idx) {
                            is_prev_seg = true;
                            break;
                        };
                        if (is_prev_seg) continue;
                    }
                }
                const param_ty = Type.fromInterned(site.ptypes.items[arg_pos]);
                const flat_param_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(param_ty)).toIntern()),
                    flat_child_typed.toRef(),
                    @intCast(1 + arg_pos),
                );
                const flat_param_store = try writer.appendStore(flat_param_ptr.toRef(), flat_arg_ref);
                try z_main.appendSlice(gpa, &.{ flat_param_ptr, flat_param_store });
            }
            // S segment head (S/R split: segments[fk-1] moved exclusively into the done road;
            // the first station fk==0 has none. val-spill fetch/store + marker-spill fetch
            // subscripts sync to fk-1; cancel checks stand independently per station.)
            if (site_idx > 0) {
                const prev_seg_idx: usize = site_idx - 1;
                for (survey.spill_values.items, 0..) |spill_val, spill_idx| {
                    {
                        var is_mark = false;
                        for (survey.zspill_marks.items) |spill_mark| if (spill_mark.marker == spill_val) {
                            is_mark = true;
                            break;
                        };
                        if (is_mark) continue;
                    }
                    var fetch_users: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                    defer fetch_users.deinit(gpa);
                    for (survey.spill_uses.items) |fetch_use| {
                        if (fetch_use.value != spill_val or fetch_use.user == survey.z_ret) continue;
                        for (survey.segments.items[prev_seg_idx].items) |member| if (member == fetch_use.user) {
                            try fetch_users.append(gpa, fetch_use.user);
                            break;
                        };
                    }
                    if (fetch_users.items.len == 0) continue;
                    const type_view = airViewOf(sema);
                    const spill_ty = type_view.typeOf(spill_val.toRef(), ip);
                    const segment_slot_ptr = try writer.appendFieldPtr(
                        Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                        seg_frame.toRef(),
                        spillSlot(ctx.spill_base, spill_idx),
                    );
                    const segment_slot_load = try writer.appendLoad(Air.internedToRef(spill_ty.toIntern()), segment_slot_ptr.toRef());
                    try z_main.appendSlice(gpa, &.{ segment_slot_ptr, segment_slot_load });
                    var fetch_walker = RefWalker{ .sema = sema };
                    for (fetch_users.items) |fetch_user| {
                        const fetch_outcome = try fetch_walker.visit(
                            fetch_user,
                            .{ .replace = .{ .old = spill_val, .new = segment_slot_load.toRef() } },
                        );
                        if (!fetch_outcome.ok) gateFail("segment fetch walker re-run failed");
                    }
                }
                for (survey.zspill_marks.items) |spill_mark| {
                    var fetch_users: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                    defer fetch_users.deinit(gpa);
                    for (survey.spill_uses.items) |fetch_use| {
                        if (fetch_use.value != spill_mark.marker) continue;
                        if (fetch_use.user == survey.z_ret) continue;
                        if (segFlowHolds(sema, survey, survey.segments.items[prev_seg_idx].items, fetch_use.user))
                            try fetch_users.append(gpa, fetch_use.user);
                    }
                    if (fetch_users.items.len == 0) continue;
                    const marker_child_ty = survey.sites.items[spill_mark.site_idx].child_r_ty;
                    // The gate already registered every zspill_mark in spill_values.
                    const marker_spill_idx = spillIndexOf(survey, spill_mark.marker) orelse gateFail("zspill marker must be registered");
                    const marker_slot_ptr = try writer.appendFieldPtr(
                        Air.internedToRef((try pt.singleMutPtrType(marker_child_ty)).toIntern()),
                        seg_frame.toRef(),
                        spillSlot(ctx.spill_base, marker_spill_idx),
                    );
                    const marker_slot_load = try writer.appendLoad(Air.internedToRef(marker_child_ty.toIntern()), marker_slot_ptr.toRef());
                    try z_main.appendSlice(gpa, &.{ marker_slot_ptr, marker_slot_load });
                    var fetch_walker = RefWalker{ .sema = sema };
                    for (fetch_users.items) |fetch_user| {
                        const fetch_outcome = try fetch_walker.visit(
                            fetch_user,
                            .{ .replace = .{ .old = spill_mark.marker, .new = marker_slot_load.toRef() } },
                        );
                        if (!fetch_outcome.ok) gateFail("marker fetch walker re-run failed");
                    }
                }
                // Expand segments segment flows per expansion point (emitSegFlow, CONT cursor
                // shared sequence).
                try emitSegFlow(pt, sema, ctx, survey.segments.items[prev_seg_idx].items);
                for (survey.spill_values.items, 0..) |spill_val, spill_idx| {
                    var defined = false;
                    for (survey.segments.items[prev_seg_idx].items) |member| if (member == spill_val) {
                        defined = true;
                        break;
                    };
                    if (!defined) continue;
                    const type_view = airViewOf(sema);
                    const spill_ty = type_view.typeOf(spill_val.toRef(), ip);
                    const setup_slot_ptr = try writer.appendFieldPtr(
                        Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                        seg_frame.toRef(),
                        spillSlot(ctx.spill_base, spill_idx),
                    );
                    const setup_slot_store = try writer.appendStore(setup_slot_ptr.toRef(), spill_val.toRef());
                    try z_main.appendSlice(gpa, &.{ setup_slot_ptr, setup_slot_store });
                }
                // Late-store immediate-predecessor-source args (segments[fpk] code already
                // executed, values ready; referenced directly into child-frame param slots;
                // R-segment call args loaded from the child frame - the first drive stores
                // the value, resume jumps straight to R past this section yet still reads
                // the child-frame passed-back value).
                for (site.args.items, 0..) |late_arg_ref, arg_pos| {
                    const arg_idx = late_arg_ref.toIndexAllowNone() orelse continue;
                    var is_prev_seg = false;
                    for (survey.segments.items[prev_seg_idx].items) |member| if (member == arg_idx) {
                        is_prev_seg = true;
                        break;
                    };
                    if (!is_prev_seg) continue;
                    const param_ty = Type.fromInterned(site.ptypes.items[arg_pos]);
                    const late_param_ptr = try writer.appendFieldPtr(
                        Air.internedToRef((try pt.singleMutPtrType(param_ty)).toIntern()),
                        flat_child_typed.toRef(),
                        @intCast(1 + arg_pos),
                    );
                    const late_param_store = try writer.appendStore(late_param_ptr.toRef(), late_arg_ref);
                    try z_main.appendSlice(gpa, &.{ late_param_ptr, late_param_store });
                }
            }
            // cancel checks are the S-segment head guard (see plantDoneSegmentGuard and its
            // call above): the done-road entry is the check point, so no check is needed
            // here - the !cancel road simply falls through to the R head, complete for
            // first entry and re-entry alike.
            // R segment buffer (setup-spill fetch + R label + re-derive + arg-back +
            // site_res + call + cmp; same derivation as the body segment).
            var header: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer header.deinit(gpa);
            // R-segment frame/base freshly derived (same S-segment mirror isolation;
            // in-segment defs, per-station self-closure; placed before setup-spill, fetched
            // for immediate use).
            const head_frame = try writer.appendBitcast(ctx.frame_ptr_ref, ctx.frame_aref);
            const head_base = try writer.appendZLabelAddr(0, ctx.refs.usize_ref);
            // R label heads the header (cancel select's !cancel road jumps straight to the R
            // head; header derivations complete for first entry and re-entry alike (unlike
            // the body layout, where setup-spill derivations sat before the label); placing
            // the head here terminates the S_k BB partition).
            try header.appendSlice(gpa, &.{ try writer.appendZLabel(site_resume_id), head_frame, head_base });
            {
                const site_args = &survey.sites.items[site_idx].args;
                for (site_args.items) |*arg_slot| {
                    const arg_idx = arg_slot.*.toIndexAllowNone() orelse continue;
                    const spill_idx = spillIndexOf(survey, arg_idx) orelse continue;
                    const type_view = airViewOf(sema);
                    const spill_ty = type_view.typeOf(arg_slot.*, ip);
                    const setup_slot_ptr = try writer.appendFieldPtr(
                        Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                        head_frame.toRef(),
                        spillSlot(ctx.spill_base, spill_idx),
                    );
                    const setup_slot_load = try writer.appendLoad(Air.internedToRef(spill_ty.toIntern()), setup_slot_ptr.toRef());
                    try header.appendSlice(gpa, &.{ setup_slot_ptr, setup_slot_load });
                    arg_slot.* = setup_slot_load.toRef();
                }
            }
            const flat_resume_child_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(survey.max_child_ty)).toIntern()),
                head_frame.toRef(),
                ctx.child_slot,
            );
            const flat_resume_child_typed = try writer.appendBitcast(
                Air.internedToRef((try pt.singleMutPtrType(site.child_ty)).toIntern()),
                flat_resume_child_ptr.toRef(),
            );
            try header.appendSlice(gpa, &.{ flat_resume_child_ptr, flat_resume_child_typed });
            const flat_child_any = try writer.appendBitcast(ctx.refs.anyopaque_ptr_ref, flat_resume_child_typed.toRef());
            try header.append(gpa, flat_child_any);
            var call_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
            defer call_args.deinit(gpa);
            try call_args.appendSlice(gpa, site.args.items);
            for (call_args.items, 0..) |*arg_slot, arg_pos| {
                const arg_idx = arg_slot.*.toIndexAllowNone() orelse continue;
                if (tagOf(sema, arg_idx) == .arg) continue;
                const param_ty = Type.fromInterned(site.ptypes.items[arg_pos]);
                const child_param_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(param_ty)).toIntern()),
                    flat_resume_child_typed.toRef(),
                    @intCast(1 + arg_pos),
                );
                const param_load = try writer.appendLoad(Air.internedToRef(param_ty.toIntern()), child_param_ptr.toRef());
                try header.appendSlice(gpa, &.{ child_param_ptr, param_load });
                arg_slot.* = param_load.toRef();
            }
            const flat_site_result: Air.Inst.Ref = blk: {
                if (site.child_r_ty.toIntern() == .void_type) break :blk ctx.refs.null_opt;
                const result_alloc = site.alloc orelse gateFail("non-void station requires the prologue alloc"); // Required by the prologue (non-void
                // stations)
                const result_any = try writer.appendBitcast(ctx.refs.anyopaque_ptr_ref, result_alloc.toRef());
                const result_opt = try writer.appendWrapOptional(ctx.refs.opt_anyopaque_ref, result_any.toRef());
                try header.appendSlice(gpa, &.{ result_any, result_opt });
                break :blk result_opt.toRef();
            };
            const flat_call = try compChildCall(
                pt, sema, writer, site.callee_ref, call_args.items,
                ctx.task_arg_idx.toRef(), flat_child_any.toRef(), flat_site_result,
            );
            try header.append(gpa, flat_call);
            const flat_cmp = try writer.appendCmpEq(flat_call.toRef(), ctx.refs.yielded_ref);
            try header.append(gpa, flat_cmp);
            try z_main.appendSlice(gpa, header.items);
            // R segment tail (F-plan zero cond: child_result_load first + unconditional pc store + select
            // routing + jump; NEXT = next station's S (last station S_END); done-road segments
            // live in S segments, yield never executes). R-segment child_result_load (same-drive done
            // values fetched directly; cross-segment values always stored to frame slots,
            // fetched in S segments; pure-read idempotent placed before jump - placing after
            // LLVM with no BB (Invalid instruction with no BB), never post-place. No
            // registration means no use points (discard shapes): skip everything (no fetch,
            // no store; zero action is correct).
            const flat_resume_addr = try writer.appendZLabelAddr(site_resume_id, ctx.refs.usize_ref);
            const flat_pc_offset = try writer.appendSub(flat_resume_addr.toRef(), head_base.toRef());
            const flat_pc_offset32 = try writer.appendTrunc(ctx.refs.u32_ref, flat_pc_offset.toRef());
            const flat_pc_field = try writer.appendFieldPtr(ctx.refs.u32_ptr_ref, head_frame.toRef(), z_frame_field_pc);
            const flat_pc_store = try writer.appendStore(flat_pc_field.toRef(), flat_pc_offset32.toRef());
            // R staticized (fcmp -> EXIT / NEXT).
            const next_station_id: u32 = if (site_idx + 1 == survey.sites.items.len)
                z_section_base + @as(u32, @intCast(survey.sites.items.len))
            else z_section_base + @as(u32, @intCast(site_idx)) + 1;
            const route_jump = try writer.appendZCondBr(flat_cmp.toRef(), ctx.z_exit_id, next_station_id);
            if (site.child_r_ty.toIntern() != .void_type) {
                if (spillIndexOf(survey, site.marker)) |marker_spill_idx| {
                    const result_alloc = site.alloc orelse gateFail("non-void station alloc must be registered"); // hit above, so the alloc is registered
                const result_load = try writer.appendLoad(Air.internedToRef(site.child_r_ty.toIntern()), result_alloc.toRef());
                try z_main.append(gpa, result_load);
                {
                    const result_slot_ptr = try writer.appendFieldPtr(
                        Air.internedToRef((try pt.singleMutPtrType(site.child_r_ty)).toIntern()),
                        head_frame.toRef(),
                        spillSlot(ctx.spill_base, marker_spill_idx),
                    );
                    const result_slot_store = try writer.appendStore(result_slot_ptr.toRef(), result_load.toRef());
                    try z_main.appendSlice(gpa, &.{ result_slot_ptr, result_slot_store });
                    }
                }
            }
            try z_main.appendSlice(gpa, &.{ flat_resume_addr, flat_pc_offset, flat_pc_offset32, flat_pc_field, flat_pc_store, route_jump });
            // S segments already emitted (with segments / cancel / tail logic; R segments route
            // only).
        }
        // S_END segment (last-station segments + result_store + jump DONE; cancel rollback
        // never passes here, straight ret.done).
        {
            const end_section_id: u32 = z_section_base + @as(u32, @intCast(survey.sites.items.len));
            const last_seg: usize = survey.sites.items.len - 1;
            // S_END frame freshly derived (in-segment def isolation).
            try z_main.append(gpa, try writer.appendZLabel(end_section_id));
            {
                const guard_cont_id = ctx.z_cont_id.*;
                ctx.z_cont_id.* += 1;
                try plantDoneSegmentGuard(pt, sema, writer, z_main, ctx, guard_cont_id);
            }
            const end_frame = try writer.appendBitcast(ctx.frame_ptr_ref, ctx.frame_aref);
            try z_main.append(gpa, end_frame);
            for (survey.spill_values.items, 0..) |spill_val, spill_idx| {
                {
                    var is_mark = false;
                    for (survey.zspill_marks.items) |spill_mark| if (spill_mark.marker == spill_val) {
                        is_mark = true;
                        break;
                    };
                    if (is_mark) continue;
                }
                var fetch_users: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                defer fetch_users.deinit(gpa);
                for (survey.spill_uses.items) |fetch_use| {
                    if (fetch_use.value != spill_val) continue;
                    // The dispatch sibling ret shares the terminal delivery (see RetDispatch).
                    if (fetch_use.user == survey.z_ret or retDispatchRetOf(survey, fetch_use.user)) {
                        try fetch_users.append(gpa, fetch_use.user);
                        continue;
                    }
                    for (survey.segments.items[last_seg].items) |member| if (member == fetch_use.user) {
                        try fetch_users.append(gpa, fetch_use.user);
                        break;
                    };
                }
                if (fetch_users.items.len == 0) continue;
                const type_view = airViewOf(sema);
                const spill_ty = type_view.typeOf(spill_val.toRef(), ip);
                const segment_slot_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                    end_frame.toRef(),
                    spillSlot(ctx.spill_base, spill_idx),
                );
                const segment_slot_load = try writer.appendLoad(Air.internedToRef(spill_ty.toIntern()), segment_slot_ptr.toRef());
                try z_main.appendSlice(gpa, &.{ segment_slot_ptr, segment_slot_load });
                var fetch_walker = RefWalker{ .sema = sema };
                for (fetch_users.items) |fetch_user| {
                    const fetch_outcome = try fetch_walker.visit(
                        fetch_user,
                        .{ .replace = .{ .old = spill_val, .new = segment_slot_load.toRef() } },
                    );
                    if (!fetch_outcome.ok) gateFail("last-segment fetch walker re-run failed");
                }
            }
            for (survey.zspill_marks.items) |spill_mark| {
                var fetch_users: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                defer fetch_users.deinit(gpa);
                for (survey.spill_uses.items) |fetch_use| {
                    if (fetch_use.value != spill_mark.marker) continue;
                    // The dispatch sibling ret shares the terminal delivery (see RetDispatch).
                    if (fetch_use.user == survey.z_ret or retDispatchRetOf(survey, fetch_use.user)) {
                        try fetch_users.append(gpa, fetch_use.user);
                        continue;
                    }
                    if (segFlowHolds(sema, survey, survey.segments.items[last_seg].items, fetch_use.user))
                        try fetch_users.append(gpa, fetch_use.user);
                }
                if (fetch_users.items.len == 0) continue;
                const marker_child_ty = survey.sites.items[spill_mark.site_idx].child_r_ty;
                // The gate already registered every zspill_mark in spill_values.
                const marker_spill_idx = spillIndexOf(survey, spill_mark.marker) orelse gateFail("zspill marker must be registered");
                const marker_slot_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(marker_child_ty)).toIntern()),
                    end_frame.toRef(),
                    spillSlot(ctx.spill_base, marker_spill_idx),
                );
                const marker_slot_load = try writer.appendLoad(Air.internedToRef(marker_child_ty.toIntern()), marker_slot_ptr.toRef());
                try z_main.appendSlice(gpa, &.{ marker_slot_ptr, marker_slot_load });
                var fetch_walker = RefWalker{ .sema = sema };
                for (fetch_users.items) |fetch_user| {
                    const fetch_outcome = try fetch_walker.visit(
                        fetch_user,
                        .{ .replace = .{ .old = spill_mark.marker, .new = marker_slot_load.toRef() } },
                    );
                    if (!fetch_outcome.ok) gateFail("marker fetch walker re-run failed");
                }
            }
            // Expand the last segment flow per expansion point (emitSegFlow).
            try emitSegFlow(pt, sema, ctx, survey.segments.items[last_seg].items);
            for (survey.spill_values.items, 0..) |spill_val, spill_idx| {
                var defined = false;
                for (survey.segments.items[last_seg].items) |member| if (member == spill_val) {
                    defined = true;
                    break;
                };
                if (!defined) continue;
                const type_view = airViewOf(sema);
                const spill_ty = type_view.typeOf(spill_val.toRef(), ip);
                const setup_slot_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                    end_frame.toRef(),
                    spillSlot(ctx.spill_base, spill_idx),
                );
                const setup_slot_store = try writer.appendStore(setup_slot_ptr.toRef(), spill_val.toRef());
                try z_main.appendSlice(gpa, &.{ setup_slot_ptr, setup_slot_store });
            }
            const ret_operand: Air.Inst.Ref = dataOf(sema, survey.z_ret).un_op;
            if (ctx.result_ptr) |result_ptr| {
                const result_store = try writer.appendStore(result_ptr, ret_operand);
                try z_main.append(gpa, result_store);
            }
            // Static direct jump to DONE.
            const z_done_jump = try writer.appendZBr(ctx.z_done_id);
            try z_main.appendSlice(gpa, &.{z_done_jump});
        }
        // Unified twin tails (isomorphic with leaf; the legacy path replicates the same shape).
        const z_done_label = try writer.appendZLabel(ctx.z_done_id);
        const z_done_ret = try writer.appendRet(ctx.refs.done_ref);
        const z_exit_label = try writer.appendZLabel(ctx.z_exit_id);
        try z_main.appendSlice(gpa, &.{ z_done_label, z_done_ret, z_exit_label, ctx.z_yield_ret });
        try writer.setMainBody(z_main.items);
        {
            zcu.comp.mutex.lock();
            defer zcu.comp.mutex.unlock();
            zcu.frame_ty_of.put(gpa, func_index, ctx.frame_ty.toIntern()) catch {};
            const owner_nav = ip.indexToKey(func_index).func.owner_nav;
            zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(owner_nav)), ctx.frame_ty.toIntern()) catch {};
        }
        log.debug("comp {} lowered: plant-flat", .{func_index});
        return true;
}

/// Else-nest + spill-fetch + twin-tail assembly (arm/join/sink shapes) for compositor
/// lowering. Same slim signature as plantFrontAssemble; header unwraps working names.
/// Single tail return true (no reject gates inside).
fn plantElseTail(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
    survey: *PlantSurvey,
    ctx: *PlantCtx,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const writer = ctx.writer;
    const z_main = ctx.z_main;
    for (survey.sites.items) |_| try ctx.prefix.append(gpa, .empty);
    var inner: ?Air.Inst.Index = null; // cond[k+1] (nested at else_k tails)
    var k: usize = survey.sites.items.len;
    // Counts down: the step lives in the body (k -= 1), so no fixed range applies.
    while (k > survey.pre_station_count) {
        k -= 1;
        const site = survey.sites.items[k];
        // Arm R first, tail-station R continuing in order (pre-prefix deducted;
        // straight degeneration unchanged).
        const resume_id: u32 = @as(u32, @intCast(k - survey.pre_station_count + 1)) +
            @as(u32, @intCast(survey.arm_sites.items.len));
        var head: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer head.deinit(gpa);
        // Setup-spill: use-point fetch (spill-registered values serving as this station's
        // args: frame-slot fetch -> stored into child-frame params + call params; later R
        // links back via arg-back reads, closing the chain loop. Constants/.arg
        // naturally skipped, absent from registration.)
        {
            const site_args = &survey.sites.items[k].args;
            for (site_args.items) |*arg_slot| {
                const arg_idx = arg_slot.*.toIndexAllowNone() orelse continue;
                const spill_idx = spillIndexOf(survey, arg_idx) orelse continue;
                const type_view = airViewOf(sema);
                const spill_ty = type_view.typeOf(arg_slot.*, ip);
                const setup_slot_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                    ctx.casted_idx.toRef(),
                    spillSlot(ctx.spill_base, spill_idx),
                );
                const setup_slot_load = try writer.appendLoad(Air.internedToRef(spill_ty.toIntern()), setup_slot_ptr.toRef());
                try head.appendSlice(gpa, &.{ setup_slot_ptr, setup_slot_load });
                arg_slot.* = setup_slot_load.toRef();
            }
        }
        // setup_k (once on first entry: child pc=0 + arg stores; single slot bitcast per
        // child frame type, zero LLVM instructions).
        const child_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(survey.max_child_ty)).toIntern()),
            ctx.casted_idx.toRef(),
            ctx.child_slot,
        );
        const child_typed = try writer.appendBitcast(
            Air.internedToRef((try pt.singleMutPtrType(site.child_ty)).toIntern()),
            child_ptr.toRef(),
        );
        const child_pc_ptr = try writer.appendFieldPtr(ctx.refs.u32_ptr_ref, child_typed.toRef(), z_frame_field_pc);
        const child_pc_store = try writer.appendStore(child_pc_ptr.toRef(), ctx.refs.zero_u32);
        try head.appendSlice(gpa, &.{ child_ptr, child_typed, child_pc_ptr, child_pc_store });
        for (site.args.items, 0..) |arg_ref, j| {
            const param_ty = Type.fromInterned(site.ptypes.items[j]);
            const param_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(param_ty)).toIntern()),
                child_typed.toRef(),
                @intCast(1 + j),
            );
            const store = try writer.appendStore(param_ptr.toRef(), arg_ref);
            try head.appendSlice(gpa, &.{ param_ptr, store });
        }
        // Resume k head (label + child pointer re-derived: setup values don't dominate
        // the station; same as the leaf resume head).
        try head.append(gpa, try writer.appendZLabel(resume_id));
        const resume_child_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(survey.max_child_ty)).toIntern()),
            ctx.casted_idx.toRef(),
            ctx.child_slot,
        );
        const resume_child_typed = try writer.appendBitcast(
            Air.internedToRef((try pt.singleMutPtrType(site.child_ty)).toIntern()),
            resume_child_ptr.toRef(),
        );
        try head.appendSlice(gpa, &.{ resume_child_ptr, resume_child_typed });
        const child_any = try writer.appendBitcast(ctx.refs.anyopaque_ptr_ref, resume_child_typed.toRef());
        try head.append(gpa, child_any);
        // Arg-back: segment-source args (R entering directly skips definition segments;
        // values = what setup stored into child-frame params, frame persistent;
        // prologue/constants used directly, dominating the whole function. The gate section
        // already guarantees early segment sources.)
        var resume_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
        defer resume_args.deinit(gpa);
        try resume_args.appendSlice(gpa, site.args.items);
        for (resume_args.items, 0..) |*arg_slot, j| {
            const arg_idx = arg_slot.*.toIndexAllowNone() orelse continue;
            // Slice hygiene: rewrite-time tags borrows already dangle (append reallocation);
            // fetch live per item (file discipline).
            if (tagOf(sema, arg_idx) == .arg) continue;
            const param_ty = Type.fromInterned(site.ptypes.items[j]);
            const param_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(param_ty)).toIntern()),
                resume_child_typed.toRef(),
                @intCast(1 + j),
            );
            const arg_load = try writer.appendLoad(Air.internedToRef(param_ty.toIntern()), param_ptr.toRef());
            try head.appendSlice(gpa, &.{ param_ptr, arg_load });
            arg_slot.* = arg_load.toRef();
        }
        // Non-void child result pointer = this station's stack alloc (prologue exact R;
        // *R -> *anyopaque -> wrap).
        const site_res: Air.Inst.Ref = blk: {
            if (site.child_r_ty.toIntern() == .void_type) break :blk ctx.refs.null_opt;
            const alloc = site.alloc orelse gateFail("non-void station requires the prologue alloc"); // Required by the prologue (non-void
            // stations)
            const alloc_any = try writer.appendBitcast(ctx.refs.anyopaque_ptr_ref, alloc.toRef());
            const alloc_opt = try writer.appendWrapOptional(ctx.refs.opt_anyopaque_ref, alloc_any.toRef());
            try head.appendSlice(gpa, &.{ alloc_any, alloc_opt });
            break :blk alloc_opt.toRef();
        };
        const call = try compChildCall(
            pt, sema, writer, site.callee_ref, resume_args.items,
            ctx.task_arg_idx.toRef(), child_any.toRef(), site_res,
        );
        try head.append(gpa, call);
        const cmp = try writer.appendCmpEq(call.toRef(), ctx.refs.yielded_ref);
        try head.append(gpa, cmp);
        // then_k (suspend arm; each arm takes addresses on its own, def closure).
        const z_resume_addr = try writer.appendZLabelAddr(resume_id, ctx.refs.usize_ref);
        // For arm shapes the pc field freshly derives inside the arm (in-arm self-closure;
        // the prologue pc_ptr stays invisible, zero sharing).
        // Straight shapes keep the prologue sharing (nested-arm reconcile already exists,
        // untouched).
        const z_pc_ptr: Air.Inst.Ref = if (survey.arm_sites.items.len > 0) blk: {
            const z_pc_field = try writer.appendFieldPtr(ctx.refs.u32_ptr_ref, ctx.casted_idx.toRef(), z_frame_field_pc);
            break :blk z_pc_field.toRef();
        } else ctx.pc_ptr_idx.toRef();
        const z_pc_offset = try writer.appendSub(z_resume_addr.toRef(), ctx.base_idx.toRef());
        const z_pc_offset32 = try writer.appendTrunc(ctx.refs.u32_ref, z_pc_offset.toRef());
        const z_pc_store = try writer.appendStore(z_pc_ptr, z_pc_offset32.toRef());
        // Static direct jump to EXIT.
        const z_exit_jump = try writer.appendZBr(ctx.z_exit_id);
        const z_then_pc: ?Air.Inst.Index = if (survey.arm_sites.items.len > 0)
            z_pc_ptr.toIndexAllowNone()
        else null;
        const then_base = [_]Air.Inst.Index{ z_resume_addr, z_pc_offset, z_pc_offset32, z_pc_store, z_exit_jump };
        const then_arm: []const Air.Inst.Index = if (z_then_pc) |pc_idx|
            &[_]Air.Inst.Index{ z_resume_addr, pc_idx, z_pc_offset, z_pc_offset32, z_pc_store, z_exit_jump }
        else &then_base;
        // Assemble else_k.
        var else_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer else_arm.deinit(gpa);
        // Assemble else_k (non-void children fetch the value first + marker remap: loads
        // sit at else heads dominating post-segments; the gate section already verified use
        // points stay inside post-segments + dbg/z_ret, rewrite-time deterministic re-runs
        // !ok -> unreachable). Marker-spill: any cross-segment use -> per-segment fetch
        // (below); no global remap here (resume skips else-head loads).
        var has_cross_seg = false;
        if (site.child_r_ty.toIntern() != .void_type) {
            for (survey.spill_uses.items) |spill_use| {
                if (spill_use.value != site.marker) continue;
                if (spill_use.user == survey.z_ret and k + 1 == survey.sites.items.len)
                    continue; // Last-station
                // tail ret = in-segment
                if (!segFlowHolds(sema, survey, survey.segments.items[k].items, spill_use.user)) {
                    has_cross_seg = true;
                    break;
                }
            }
        }
        // Else heads first load the stack alloc (same-drive done value; cross-segment
        // values stored into frame slots, the rest global-remapped in-segment).
        if (site.child_r_ty.toIntern() != .void_type) {
            const child_slot_ptr = site.alloc orelse gateFail("non-void station alloc must be registered"); // Required by the prologue (non-void
            // stations)
            const child_result_load = try writer.appendLoad(Air.internedToRef(site.child_r_ty.toIntern()), child_slot_ptr.toRef());
            try else_arm.append(gpa, child_result_load);
            if (has_cross_seg) {
                // Cross-segment: done arms store into frame slots (multi-store; val/marker
                // spill fetch per segment). survey already registered site.marker.
                const marker_spill_idx = spillIndexOf(survey, site.marker) orelse gateFail("cross-segment marker spill must be registered");
                const merge_slot_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(site.child_r_ty)).toIntern()),
                    ctx.casted_idx.toRef(),
                    spillSlot(ctx.spill_base, marker_spill_idx),
                );
                const merge_slot_store = try writer.appendStore(merge_slot_ptr.toRef(), child_result_load.toRef());
                try else_arm.appendSlice(gpa, &.{ merge_slot_ptr, merge_slot_store });
            } else {
            var walker = RefWalker{ .sema = sema };
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |j| {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == site.marker) continue;
                const outcome = try walker.visit(user,
                    .{ .replace = .{ .old = site.marker, .new = child_result_load.toRef() } });
                if (!outcome.ok) gateFail("marker remap walker re-run failed"); // Same input verified at the gate section;
                // deterministic re-runs must be ok
            }
            }
        }
        // Val-spill: in-segment use-point fetch (segment-head loads dominate segment
        // bodies; single users remapped per point, multiple segments fetch without
        // crosstalk).
        for (survey.spill_values.items, 0..) |spill_val, spill_idx| {
            // Marker frame slots take marker-spill (the val-spill loop skips them, no
            // double fetch).
            {
                var is_mark = false;
                for (survey.zspill_marks.items) |spill_mark| if (spill_mark.marker == spill_val) {
                    is_mark = true;
                    break;
                };
                if (is_mark) continue;
            }
            var use_list: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer use_list.deinit(gpa);
            for (survey.spill_uses.items) |spill_use| {
                if (spill_use.value != spill_val or spill_use.user == survey.z_ret) continue;
                for (survey.segments.items[k].items) |member| if (member == spill_use.user) {
                    try use_list.append(gpa, spill_use.user);
                    break;
                };
            }
            if (use_list.items.len == 0) continue;
            const type_view = airViewOf(sema);
            const spill_ty = type_view.typeOf(spill_val.toRef(), ip);
            const slot_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                ctx.casted_idx.toRef(),
                spillSlot(ctx.spill_base, spill_idx),
            );
            const slot_load = try writer.appendLoad(Air.internedToRef(spill_ty.toIntern()), slot_ptr.toRef());
            try else_arm.appendSlice(gpa, &.{ slot_ptr, slot_load });
            var walker = RefWalker{ .sema = sema };
            for (use_list.items) |use_ref| {
                const outcome = try walker.visit(use_ref, .{
                    .replace = .{ .old = spill_val, .new = slot_load.toRef() },
                });
                if (!outcome.ok) gateFail("val-spill remap walker re-run failed"); // Registered at the gate section; deterministic
                // re-runs must be ok
            }
        }
        // Marker-spill: cross-segment use-point fetch (child results need no store slots;
        // this-station segments + last-station tail ret use points each fetch).
        for (survey.zspill_marks.items) |marker_spill| {
            var use_list: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer use_list.deinit(gpa);
            for (survey.spill_uses.items) |spill_use| {
                if (spill_use.value != marker_spill.marker) continue;
                if (spill_use.user == survey.z_ret) {
                    if (k + 1 == survey.sites.items.len) try use_list.append(gpa, spill_use.user);
                    continue;
                }
                if (segFlowHolds(sema, survey, survey.segments.items[k].items, spill_use.user))
                    try use_list.append(gpa, spill_use.user);
            }
            if (use_list.items.len == 0) continue;
            const marker_child_ty = survey.sites.items[marker_spill.site_idx].child_r_ty;
            // Source = marker spill frame slots (done arms already stored; only the source
            // swapped). survey already registered marker_spill.marker.
            const marker_spill_idx = spillIndexOf(survey, marker_spill.marker) orelse gateFail("marker spill must be registered");
            const marker_slot_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(marker_child_ty)).toIntern()),
                ctx.casted_idx.toRef(),
                spillSlot(ctx.spill_base, marker_spill_idx),
            );
            const marker_slot_load = try writer.appendLoad(Air.internedToRef(marker_child_ty.toIntern()), marker_slot_ptr.toRef());
            try else_arm.appendSlice(gpa, &.{ marker_slot_ptr, marker_slot_load });
            var walker = RefWalker{ .sema = sema };
            for (use_list.items) |use_ref| {
                const outcome = try walker.visit(use_ref,
                    .{ .replace = .{ .old = marker_spill.marker, .new = marker_slot_load.toRef() } });
                if (!outcome.ok) gateFail("marker spill remap walker re-run failed"); // Registered at the gate section; deterministic
                // re-runs must be ok
            }
        }
        // Station continuation from here on: the segment tail (user code), the spill
        // material and the next station's head (or the tail return). It all goes into
        // `cont` rather than straight onto else_arm, because the cooperative-cancel guard
        // has to sit in front of the user code (spec section 5.5.4: the z_call done case
        // checks canceling before anything else runs, so a pending cancel cuts the tail
        // instead of executing it - the net regressions ran exactly this tail). The value
        // shuffling above (child result load, merge/marker slots) stays outside the guard:
        // it is compiler-generated, side-effect free, and cancel unwinds past its results.
        var cont: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer cont.deinit(gpa);
        try cont.appendSlice(gpa, survey.segments.items[k].items);
        // Val-spill: in-segment definitions spilled at stores (segment tails;
        // post-segment/tail use points live on through the frame, first entry ahead +
        // main-trunk order iron rule).
        for (survey.spill_values.items, 0..) |spill_val, spill_idx| {
            var defined = false;
            for (survey.segments.items[k].items) |member| if (member == spill_val) {
                defined = true;
                break;
            };
            if (!defined) continue;
            const type_view = airViewOf(sema);
            const spill_ty = type_view.typeOf(spill_val.toRef(), ip);
            const store_slot_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                ctx.casted_idx.toRef(),
                spillSlot(ctx.spill_base, spill_idx),
            );
            const store_slot_store = try writer.appendStore(store_slot_ptr.toRef(), spill_val.toRef());
            try cont.appendSlice(gpa, &.{ store_slot_ptr, store_slot_store });
        }
        if (k + 1 == survey.sites.items.len) {
            // Val-spill: tail-ret cross-segment use-point fetch (last-station else head,
            // dominating result_store; single-point remap).
            // Marker tail rets take marker-spill (skipped here, no double fetch).
            for (survey.spill_values.items, 0..) |spill_val, spill_idx| {
                {
                    var is_mark = false;
                    for (survey.zspill_marks.items) |spill_mark| if (spill_mark.marker == spill_val) {
                        is_mark = true;
                        break;
                    };
                    if (is_mark) continue;
                }
                var need = false;
                for (survey.spill_uses.items) |spill_use|
                    if (spill_use.value == spill_val and spill_use.user == survey.z_ret) {
                    need = true;
                    break;
                };
                if (!need) continue;
                const type_view = airViewOf(sema);
                const spill_ty = type_view.typeOf(spill_val.toRef(), ip);
                const slot_ptr = try writer.appendFieldPtr(
                    Air.internedToRef((try pt.singleMutPtrType(spill_ty)).toIntern()),
                    ctx.casted_idx.toRef(),
                    spillSlot(ctx.spill_base, spill_idx),
                );
                const slot_load = try writer.appendLoad(Air.internedToRef(spill_ty.toIntern()), slot_ptr.toRef());
                try cont.appendSlice(gpa, &.{ slot_ptr, slot_load });
                var walker = RefWalker{ .sema = sema };
                const outcome = try walker.visit(survey.z_ret, .{
                    .replace = .{ .old = spill_val, .new = slot_load.toRef() },
                });
                if (!outcome.ok) gateFail("tail-ret remap walker re-run failed"); // Registered at the gate section; deterministic
                // re-runs must be ok
            }
            // Read tail ret operands live (fresh values after marker remap; spill sync
            // overwrites this key).
            const z_ret_operand: Air.Inst.Ref = dataOf(sema, survey.z_ret).un_op;
            if (ctx.result_ptr) |result_ptr| {
                const result_store = try writer.appendStore(result_ptr, z_ret_operand);
                try cont.append(gpa, result_store);
            }
            // else arm statically jumps straight to DONE.
            const z_done_jump = try writer.appendZBr(ctx.z_done_id);
            try cont.appendSlice(gpa, &.{z_done_jump});
        } else {
            try cont.appendSlice(gpa, ctx.prefix.items[k + 1].items);
            try cont.append(gpa, inner.?);
        }
        try plantCancelGuard(pt, sema, writer, ctx, cont.items, &else_arm);
        const cond_pay = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(then_arm.len),
            .else_body_len = @intCast(else_arm.items.len),
            .branch_hints = .{},
        });
        try sema.air_extra.ensureUnusedCapacity(gpa, then_arm.len + else_arm.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_arm.items));
        const cond = try writer.appendInstIndex(.{ .tag = .cond_br, .data = .{ .pl_op = .{
            .operand = cmp.toRef(), .payload = cond_pay,
        } } });
        if (k == survey.pre_station_count) try z_main.appendSlice(gpa, head.items);
        if (k > survey.pre_station_count) try ctx.prefix.items[k].appendSlice(gpa, head.items);
        if (k == survey.pre_station_count) try z_main.append(gpa, cond);
        inner = cond;
    }
    // Unified twin tails (isomorphic with leaf): DONE the sole completion return point,
    // EXIT the sole suspend return point.
    const z_done_label = try writer.appendZLabel(ctx.z_done_id);
    const z_done_ret = try writer.appendRet(ctx.refs.done_ref);
    const z_exit_label = try writer.appendZLabel(ctx.z_exit_id);
    try z_main.appendSlice(gpa, &.{ z_done_label, z_done_ret, z_exit_label, ctx.z_yield_ret });
    try writer.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, ctx.frame_ty.toIntern()) catch {};
        const owner_nav = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(owner_nav)), ctx.frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant (sites={})", .{ func_index, survey.sites.items.len });
    return true;
}

/// Composite (z_call-only) lowering: survey, prepare, then one of the arm/switch/loop/flat/
/// else-tail assemblers. Every give-up point logs a `comp plant bail ... site=` line: the gates
/// reject by returning false, and the marker they leave behind only says that some step stopped,
/// so without the log every diagnosis had to reverse-engineer the source shape (see the ledger's
/// G3 z_call family). The log makes the synthesis readable as the script it is.
fn lowerCompPlant(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    if (enable_flat_cfg_spike) {
        try flatCfgSpikePlanProbe(func_index, sema);
        // The flat emitter owns the whole body or none of it: it mutates only after its scope
        // gate, so a decline restores exactly what the existing pipeline handed over. The
        // frame keys are dropped on decline because a partial attempt may have registered
        // them.
        var flat_snapshot = try ZSnapshot.capture(sema);
        defer flat_snapshot.release(sema);
        if (try flatCfgEmitPlan(pt, func_index, sema)) return true;
        flat_snapshot.restore(sema);
        dropFrameKeys(pt, func_index);
    }
    var survey: PlantSurvey = .{};
    defer survey.deinit(gpa);
    log.debug("comp plant func={} stage=survey", .{@intFromEnum(func_index)});
    switch (try plantSurveyShape(pt, func_index, sema, &survey)) {
        .rejected => {
            log.debug("comp plant bail func={} site=survey", .{@intFromEnum(func_index)});
            return false;
        },
        // Loop fast path admitted by the survey; lowered here, after the survey's
        // borrows are dead (the survey itself grows nothing).
        .fast_loop => {
            const loop_site = &(survey.loop_site orelse {
                log.debug("comp plant bail func={} site=fast-loop-slot", .{@intFromEnum(func_index)});
                return false;
            });
            return try lowerCompLoopBodyFast(
                pt,
                sema,
                func_index,
                survey.result_ty,
                survey.user_count,
                loop_site,
            );
        },
        .proceed => {},
    }
    // Compositor working storage (plant frame; ctx borrows it, see the PlantCtx
    // contract). Addressed here so plantPrepare receives it by pointer; derived
    // products escape via the ctx fill at the prepare tail.
    var writer = LowerWriter{ .sema = sema };
    var z_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_main.deinit(gpa);
    var dispatch_ids: std.ArrayListUnmanaged(u32) = .empty;
    defer dispatch_ids.deinit(gpa);
    // Prefix-bucket storage (appended by the else/tail assembly below; untouched by
    // plantFrontAssemble).
    var prefix: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty;
    defer {
        for (prefix.items) |*prefix_buf| prefix_buf.deinit(gpa);
        prefix.deinit(gpa);
    }
    // CONT cursor storage; dummy init (plantPrepare assigns the real base
    // unconditionally before first use in plantFrontAssemble).
    var z_cont_id: u32 = 0;
    // Assembly session carrier (filled by plantPrepare; plantFrontAssemble assigns
    // z_yield_ret/is_flat_line before any read; prefix address fixed below post-fill).
    var ctx: PlantCtx = undefined;
    if (!try plantPrepare(
        pt, func_index, sema, &survey, &writer, &z_main, &dispatch_ids, &z_cont_id, &ctx,
    )) {
        log.debug("comp plant bail func={} site=prepare", .{@intFromEnum(func_index)});
        return false;
    }
    // Prefix address fixed after the fill (plantPrepare leaves .prefix undefined).
    ctx.prefix = &prefix;
    // Arm/straight prologue + main trunk. Null = proceed to switch/loop lowering;
    // non-null = plant verdict (true = join/sink-free shape completed to twin tails
    // here; false = early-exit gate reject).
    if (try plantFrontAssemble(pt, func_index, sema, &survey, &ctx)) |verdict| {
        if (!verdict) log.debug("comp plant bail func={} site=front-assemble", .{@intFromEnum(func_index)});
        return verdict;
    }
    if (ctx.survey.switch_site) |*swsp| {
        const ok_switch = try lowerCompSwitch(&ctx, swsp);
        if (!ok_switch) log.debug("comp plant bail func={} site=switch", .{@intFromEnum(func_index)});
        return ok_switch;
    }
    if (ctx.survey.loop_site) |*loop_site| {
        if (loop_site.body_line) {
            for (ctx.survey.pre_code.items) |param_idx| {
                const param_tag = tagOf(ctx.sema, param_idx);
                if (param_tag == .alloc) {
                    try ctx.z_main.append(gpa, param_idx);
                    continue;
                }
                // dbg attachments always skipped (old operand references must not enter the
                // reachable body; rewriting already swapped fresh, no replay needed).
                if (param_tag == .dbg_var_ptr or param_tag == .dbg_var_val or param_tag == .dbg_arg_inline) continue;
                if (isDbgDecoration(param_tag)) continue;
                log.debug("comp plant bail func={} site=front-segment", .{@intFromEnum(func_index)});
                return false; // Front-segment other shapes -> explicitly rejected (no silent
                // resurrection)
            }
        }
        const ok_loop = try lowerCompLoop(&ctx, loop_site);
        if (!ok_loop) log.debug("comp plant bail func={} site=loop", .{@intFromEnum(func_index)});
        return ok_loop;
    }
    if (ctx.is_flat_line) {
        const ok_flat = try plantFlatSegments(pt, func_index, sema, &survey, &ctx);
        if (!ok_flat) log.debug("comp plant bail func={} site=flat", .{@intFromEnum(func_index)});
        return ok_flat;
    }
    const ok_else_tail = try plantElseTail(pt, func_index, sema, &survey, &ctx);
    if (!ok_else_tail) log.debug("comp plant bail func={} site=else-tail", .{@intFromEnum(func_index)});
    return ok_else_tail;
}

fn lowerCompositor(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
) Zcu.SemaError!bool {
    // Plant handles every shape (other shapes explicitly rejected, leftover markers ->
    // codegen TODO with old semantics).
    return try lowerCompPlant(pt, func_index, sema);
}

// ==== Part 15: RefWalker (operand find/replace/verify) ====
/// AIR omniscient Ref visitor (param uses rewriting + cross-block checks).
/// Design: layer-1 generically handles Data variants (all tags auto-covered); layer-2
/// handles per-tag extras containing Refs; anything unknown returns ok=false (callers skip
/// the function, preserving the baseline).
/// Constraints: no appends inside visit (slice-stability assumption); Ref comparison
/// always passes the toIndex guard (interned refs of types/consts auto-excluded,
/// preventing crosstalk).
/// Operand walker generic over Sema constness (single traversal, zero drift).
/// FindWalker (*const Sema) is structurally write-incapable: replace writes need a
/// caller-supplied mutable pointer, and writableRef/writableExtra prune the mutable address before
/// analysis (comptime branch), so const-side slot calls always carry null (a replace
/// ctx arriving with null fails loudly in slot, never silently).
fn Walker(comptime SemaPtr: type) type {
    const read_only = SemaPtr == *const Sema;
    return struct {
        sema: SemaPtr,
        const Self = @This();

    const VisitContext = union(enum) {
        find: Air.Inst.Index,
        replace: struct { old: Air.Inst.Index, new: Air.Inst.Ref },
        // Self-check assertion: verify operand reference integrity (defined-set miss =
        // dangling -> ok=false; infallible: contains is read-only, diagnostics go to log).
        verify: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    };
    const VisitResult = struct { ok: bool, found: bool };

    /// Mutable-address supplier for replace writes (const side prunes to null).
    fn writableRef(_: *Self, ptr: anytype) ?*Air.Inst.Ref {
        if (read_only) return null;
        return ptr;
    }
    fn writableExtra(_: *Self, ptr: anytype) ?*Air.Inst.Ref {
        if (read_only) return null;
        return @ptrCast(ptr);
    }
    fn slot(_: *Self, value_ref: Air.Inst.Ref, ptr: ?*Air.Inst.Ref, ctx: VisitContext) VisitResult {
        const operand_idx = value_ref.toIndex() orelse return .{ .ok = true, .found = false };
        switch (ctx) {
            .find => |target| return .{ .ok = true, .found = operand_idx == target },
            .verify => |set| {
                if (set.contains(operand_idx)) return .{ .ok = true, .found = false };
                log.debug("zassert: dangling operand ref %{}", .{@intFromEnum(operand_idx)});
                return .{ .ok = false, .found = false };
            },
            .replace => |replacement| {
                if (operand_idx != replacement.old) return .{ .ok = true, .found = false };
                const dest_ptr = ptr orelse {
                    log.debug("zassert: replace on read-only walker", .{});
                    return .{ .ok = false, .found = false };
                };
                dest_ptr.* = replacement.new;
                return .{ .ok = true, .found = true };
            },
        }
    }

    fn extra(walker: *Self, tag: Air.Inst.Tag, payload: u32, ctx: VisitContext) VisitResult {
        const items = walker.sema.air_extra.items;
        const bin_pair = struct {
            fn apply_pair(nested_walker: *Self, pair_idx: u32, inner_ctx: VisitContext) VisitResult {
                const first_ptr = &nested_walker.sema.air_extra.items[pair_idx];
                const second_ptr = &nested_walker.sema.air_extra.items[pair_idx + 1];
                const first_result = nested_walker.slot(@as(Air.Inst.Ref, @enumFromInt(first_ptr.*)), nested_walker.writableExtra(first_ptr), inner_ctx);
                const second_result = nested_walker.slot(@as(Air.Inst.Ref, @enumFromInt(second_ptr.*)), nested_walker.writableExtra(second_ptr), inner_ctx);
                return .{ .ok = first_result.ok and second_result.ok, .found = first_result.found or second_result.found };
            }
        }.apply_pair;
        switch (tag) {
            // Bin shape {lhs, rhs} (ty_pl family is the TyPlBin group; pl_op family is
            // select/mul_add).
            .slice, .slice_elem_ptr, .ptr_elem_ptr, .ptr_add, .ptr_sub,
            .add_with_overflow, .sub_with_overflow, .mul_with_overflow, .shl_with_overflow,
            .select, .mul_add, .cmp_vector, .cmp_vector_optimized,
            .z_resume, .z_cancel,
            => return bin_pair(walker, payload, ctx),
            // vector_store_elem payload same as Bin (vector_ptr handled at the variant
            // layer).
            .vector_store_elem => return bin_pair(walker, payload, ctx),
            .struct_field_ptr, .struct_field_val => {
                const extra_ptr = &items[payload];
                return walker.slot(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
            },
            .union_init => {
                const extra_ptr = &items[payload + 1];
                return walker.slot(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
            },
            .field_parent_ptr => {
                const extra_ptr = &items[payload];
                return walker.slot(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
            },
            .cmpxchg_weak, .cmpxchg_strong => {
                const first_ptr = &items[payload];
                const second_ptr = &items[payload + 1];
                const third_ptr = &items[payload + 2];
                const first_result = walker.slot(@as(Air.Inst.Ref, @enumFromInt(first_ptr.*)), walker.writableExtra(first_ptr), ctx);
                const second_result = walker.slot(@as(Air.Inst.Ref, @enumFromInt(second_ptr.*)), walker.writableExtra(second_ptr), ctx);
                const third_result = walker.slot(@as(Air.Inst.Ref, @enumFromInt(third_ptr.*)), walker.writableExtra(third_ptr), ctx);
                return .{
                    .ok = first_result.ok and second_result.ok and third_result.ok, .found = first_result.found or second_result.found or third_result.found,
                };
            },
            .atomic_rmw => {
                const extra_ptr = &items[payload];
                return walker.slot(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
            },
            .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                const operand_count: usize = @intCast(items[payload]);
                var all_ok = true;
                var found = false;
                for (0..operand_count) |k| {
                    const extra_ptr = &items[payload + 1 + k];
                    const result = walker.slot(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
                    all_ok = all_ok and result.ok;
                    found = found or result.found;
                }
                return .{ .ok = all_ok, .found = found };
            },
            // No Ref extra (bodies are index lists/u32/strings/types, safely ignored).
            .block, .dbg_inline_block, .loop, .cond_br,
            .@"try", .try_cold, .try_ptr, .try_ptr_cold,
            .z_labeladdr, .z_indirectbr,
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline,
            => return .{ .ok = true, .found = false },
            // Uncovered (with Ref extra or unknown): conservatively skip the function.
            else => return .{ .ok = false, .found = false },
        }
    }

    /// Visit the argument table of the call a `z_call` marker owns. The inner call is cut out of
    /// the block flow, so it is not a body member and has no segment of its own: no body scan
    /// reaches its arguments, and the marker stands in for it without duplicating a ref (the
    /// args stay in the inner table). Not folded into `visit`, because the shape-driven passes
    /// read those same arguments through their own survey and must keep the operand view they
    /// were written against.
    fn visitStationArgs(walker: *Self, marker: Air.Inst.Index, ctx: VisitContext) VisitResult {
        const tags = walker.sema.air_instructions.items(.tag);
        if (tags[@intFromEnum(marker)] != .@"z_call") return .{ .ok = true, .found = false };
        const payload = walker.sema.air_instructions.items(.data)[@intFromEnum(marker)].ty_pl.payload;
        const inner_idx: Air.Inst.Index = @enumFromInt(walker.sema.air_extra.items[payload + 1]);
        const inner_tag = tags[@intFromEnum(inner_idx)];
        switch (inner_tag) {
            .call, .call_always_tail, .call_never_tail, .call_never_inline => {},
            else => return .{ .ok = true, .found = false },
        }
        const inner_payload = walker.sema.air_instructions.items(.data)[@intFromEnum(inner_idx)].pl_op.payload;
        return walker.extra(inner_tag, inner_payload, ctx);
    }

    fn visit(walker: *Self, idx: Air.Inst.Index, ctx: VisitContext) Zcu.SemaError!VisitResult {
        const sema = walker.sema;
        const tags = sema.air_instructions.items(.tag);
        const datas = sema.air_instructions.items(.data);
        const tag = tags[@intFromEnum(idx)];
        // tag switch: variant membership follows print.zig grouping (miscategorization =
        // bad decoding; better to leak into else and skip).
        switch (tag) {
            // un_op (print writeUnOp group): single value operand.
            .is_null, .is_non_null, .is_null_ptr, .is_non_null_ptr, .is_err, .is_non_err,
            .is_err_ptr, .is_non_err_ptr, .ret, .ret_safe, .ret_load, .is_named_enum_value,
            .tag_name, .error_name, .sqrt, .sin, .cos, .tan, .exp, .exp2, .log, .log2,
            .log10, .floor, .ceil, .round, .trunc_float, .neg, .neg_optimized,
            .cmp_lt_errors_len, .set_err_return_trace, .c_va_end,
            => {
                const data_ptr = &datas[@intFromEnum(idx)].un_op;
                return walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
            },
            // bin_op (print writeBinOp group): dual value operands.
            .add, .add_optimized, .add_safe, .add_wrap, .add_sat, .sub, .sub_optimized,
            .sub_safe, .sub_wrap, .sub_sat, .mul, .mul_optimized, .mul_safe, .mul_wrap,
            .mul_sat, .div_float, .div_trunc, .div_floor, .div_exact, .rem, .mod,
            .bit_and, .bit_or, .xor, .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt,
            .cmp_neq, .bool_and, .bool_or, .store, .store_safe, .array_elem_val,
            // Atomic stores share the bin shape (Sema's storePtr2 calls addBinOp for every
            // store tag: lhs = pointer, rhs = value). Missing them made the walker abstain
            // (ok = false), and the leaf's crossing scan treats that as a decline, so a z_fn
            // holding one atomic store kept its marker and only the codegen backstop fired
            // (G3 z_yield family, `atomic-store-cross`).
            .atomic_store_unordered, .atomic_store_monotonic, .atomic_store_release,
            .atomic_store_seq_cst,
            .slice_elem_val, .ptr_elem_val, .shl, .shl_exact, .shl_sat, .shr, .shr_exact,
            .set_union_tag, .min, .max, .div_float_optimized, .div_trunc_optimized,
            .div_floor_optimized, .div_exact_optimized, .rem_optimized, .mod_optimized,
            .cmp_lt_optimized, .cmp_lte_optimized, .cmp_eq_optimized, .cmp_gte_optimized,
            .cmp_gt_optimized, .cmp_neq_optimized, .memcpy, .memmove, .memset, .memset_safe,
            => {
                const lhs_ptr = &datas[@intFromEnum(idx)].bin_op.lhs;
                const rhs_ptr = &datas[@intFromEnum(idx)].bin_op.rhs;
                const lhs_result = walker.slot(lhs_ptr.*, walker.writableRef(lhs_ptr), ctx);
                const rhs_result = walker.slot(rhs_ptr.*, walker.writableRef(rhs_ptr), ctx);
                return .{ .ok = lhs_result.ok and rhs_result.ok, .found = lhs_result.found or rhs_result.found };
            },
            // ty_pl + Ref array (aggregate_init): the elements are the extra table, one Ref
            // each, counted by the aggregate type (struct fields / array / vector len; see
            // InternPool.aggregateTypeLen). Struct literals land here, so leaving it to the
            // unknown-tag abstain would reject every function that builds an aggregate.
            .aggregate_init => {
                const ty_pl = datas[@intFromEnum(idx)].ty_pl;
                const agg_ty = ty_pl.ty.toType();
                const elem_count: usize = @intCast(agg_ty.arrayLen(sema.pt.zcu));
                const items = sema.air_extra.items;
                var all_ok = true;
                var found = false;
                var elem_idx: usize = 0;
                while (elem_idx < elem_count) : (elem_idx += 1) {
                    const elem_ptr = &items[ty_pl.payload + elem_idx];
                    const elem_result = walker.slot(
                        @as(Air.Inst.Ref, @enumFromInt(elem_ptr.*)),
                        walker.writableExtra(elem_ptr),
                        ctx,
                    );
                    all_ok = all_ok and elem_result.ok;
                    found = found or elem_result.found;
                }
                return .{ .ok = all_ok, .found = found };
            },
            // ty_op (print writeTyOp group + z_yield family): swap only the operand (type
            // crosstalk on ty handled by the toIndex guard).
            .not, .bitcast, .load, .fptrunc, .fpext, .intcast, .intcast_safe, .trunc,
            .optional_payload, .optional_payload_ptr, .optional_payload_ptr_set,
            .errunion_payload_ptr_set, .wrap_optional, .unwrap_errunion_payload,
            .unwrap_errunion_err, .unwrap_errunion_payload_ptr, .unwrap_errunion_err_ptr,
            .wrap_errunion_payload, .wrap_errunion_err, .slice_ptr, .slice_len,
            .ptr_slice_len_ptr, .ptr_slice_ptr_ptr, .struct_field_ptr_index_0,
            .struct_field_ptr_index_1, .struct_field_ptr_index_2, .struct_field_ptr_index_3,
            .array_to_slice, .float_from_int, .splat, .int_from_float,
            .int_from_float_optimized, .int_from_float_safe, .int_from_float_optimized_safe,
            .get_union_tag, .clz, .ctz, .popcount, .byte_swap, .bit_reverse, .abs,
            .error_set_has_value, .addrspace_cast, .c_va_arg, .c_va_copy,
            .z_yield, .z_task, .z_task_ty,
            => {
                const data_ptr = &datas[@intFromEnum(idx)].ty_op.operand;
                return walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
            },
            // Value-less Refs (no_op/.ty/.arg/dbg/repeat/inferred/ty_nav family): safely
            // ignored.
            .trap, .breakpoint, .dbg_empty_stmt, .unreach, .ret_addr, .frame_addr,
            .save_err_return_trace_index, .alloc, .ret_ptr, .err_return_trace, .c_va_start,
            .arg, .dbg_stmt, .repeat, .inferred_alloc, .inferred_alloc_comptime,
            .runtime_nav_ptr,
            .z_label,
            // z_br payload is a pure id (ZLabel alias), no value references.
            .z_br,
            => return .{ .ok = true, .found = false },
            // br: swap only the operand (block_inst is an index). switch_dispatch takes
            // the SKIP road.
            .br => {
                const data_ptr = &datas[@intFromEnum(idx)].br.operand;
                return walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
            },
            // pl_op + no Ref extra: swapping the operand suffices.
            .cond_br, .@"try", .try_cold, .try_ptr, .try_ptr_cold,
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline, .wasm_memory_grow,
            .z_indirectbr,
            // z_condbr payload is a pure id pair (ZCondBr); only the operand is
            // a true reference.
            .z_condbr,
            => {
                const data_ptr = &datas[@intFromEnum(idx)].pl_op.operand;
                return walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
            },
            // pl_op + switch extra: swap only the operand (the tested value is the true
            // reference); skip all of extra - hints are u32 bags, items/ranges are
            // comptime constants (toIndex always null, swapping harmless but pointless),
            // bodies are index tables (flat scan covers each). Swapping the match table by
            // mistake = silent miscompile, so explicitly skipped.
            .switch_br, .loop_switch_br => {
                const data_ptr = &datas[@intFromEnum(idx)].pl_op.operand;
                return walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
            },
            // pl_op+Bin extra:operand+lhs/rhs.
            .select, .mul_add => {
                const data_ptr = &datas[@intFromEnum(idx)].pl_op.operand;
                const operand_result = walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
                const extra_result = walker.extra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                return .{ .ok = operand_result.ok and extra_result.ok, .found = operand_result.found or extra_result.found };
            },
            // asm: the Ref operands live in the extra record (output pointers first, then input
            // values), so the generic "no Ref extra" arm would abstain and the callers read that
            // as a decline (the same class of gap as the atomic store above). Walk the Ref table
            // by hand: the clobber value is an interned constant and the source strings follow
            // the Refs, so only the leading outputs_len + inputs_len entries are references.
            .assembly => {
                const ty_pl = datas[@intFromEnum(idx)].ty_pl;
                const asm_extra = airViewOf(sema).extraData(Air.Asm, ty_pl.payload);
                const ref_count: usize = @as(usize, asm_extra.data.flags.outputs_len) +
                    asm_extra.data.inputs_len;
                var all_ok = true;
                var found = false;
                for (0..ref_count) |k| {
                    const ref_ptr = &sema.air_extra.items[asm_extra.end + k];
                    const ref_result = walker.slot(
                        @as(Air.Inst.Ref, @enumFromInt(ref_ptr.*)),
                        walker.writableExtra(ref_ptr),
                        ctx,
                    );
                    all_ok = all_ok and ref_result.ok;
                    found = found or ref_result.found;
                }
                return .{ .ok = all_ok, .found = found };
            },
            // pl_op+AtomicRmw extra:operand+extra.operand.
            .atomic_rmw => {
                const data_ptr = &datas[@intFromEnum(idx)].pl_op.operand;
                const operand_result = walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
                const extra_result = walker.extra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                return .{ .ok = operand_result.ok and extra_result.ok, .found = operand_result.found or extra_result.found };
            },
            // pl_op + Call extra: func (operand) + args table.
            .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                const data_ptr = &datas[@intFromEnum(idx)].pl_op.operand;
                const operand_result = walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
                const extra_result = walker.extra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                return .{ .ok = operand_result.ok and extra_result.ok, .found = operand_result.found or extra_result.found };
            },
            // ty_pl + no Ref extra (index bodies/u32): safely ignored.
            .block, .dbg_inline_block, .loop, .z_labeladdr,
            => return .{ .ok = true, .found = false },
            // ty_pl + z marker (with Ref extra): z_call trailing's unique inner `.call` ref
            // (args_len counts only; user args belong to inner, no double ownership);
            // z_spawn = ZSpawn{allocator, call, alloc}, visit all three slots.
            .@"z_call" => {
                const payload = datas[@intFromEnum(idx)].ty_pl.payload;
                const extra_ptr = &walker.sema.air_extra.items[payload + 1];
                return walker.slot(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
            },
            .z_spawn => {
                const payload = datas[@intFromEnum(idx)].ty_pl.payload;
                const items = walker.sema.air_extra.items;
                const first_ptr = &items[payload];
                const second_ptr = &items[payload + 1];
                const third_ptr = &items[payload + 2];
                const first_result = walker.slot(@as(Air.Inst.Ref, @enumFromInt(first_ptr.*)), walker.writableExtra(first_ptr), ctx);
                const second_result = walker.slot(@as(Air.Inst.Ref, @enumFromInt(second_ptr.*)), walker.writableExtra(second_ptr), ctx);
                const third_result = walker.slot(@as(Air.Inst.Ref, @enumFromInt(third_ptr.*)), walker.writableExtra(third_ptr), ctx);
                return .{
                    .ok = first_result.ok and second_result.ok and third_result.ok, .found = first_result.found or second_result.found or third_result.found,
                };
            },
            // ty_pl + Bin extra (TyPlBin group + z dual channel): lhs/rhs.
            .slice, .slice_elem_ptr, .ptr_elem_ptr, .ptr_add, .ptr_sub,
            .add_with_overflow, .sub_with_overflow, .mul_with_overflow, .shl_with_overflow,
            .z_resume, .z_cancel,
            => return walker.extra(tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
            // ty_pl + misc Ref extra (1-3 slots each, see extra()): handle per tag.
            .struct_field_ptr, .struct_field_val, .union_init, .field_parent_ptr,
            .cmpxchg_weak, .cmpxchg_strong, .cmp_vector, .cmp_vector_optimized,
            => return walker.extra(tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
            // Independent variants: atomic_load/prefetch/reduce/vector_store_elem.
            .atomic_load => {
                const data_ptr = &datas[@intFromEnum(idx)].atomic_load.ptr;
                return walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
            },
            .prefetch => {
                const data_ptr = &datas[@intFromEnum(idx)].prefetch.ptr;
                return walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
            },
            .reduce, .reduce_optimized => {
                const data_ptr = &datas[@intFromEnum(idx)].reduce.operand;
                return walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
            },
            .vector_store_elem => {
                const data_ptr = &datas[@intFromEnum(idx)].vector_store_elem.vector_ptr;
                const operand_result = walker.slot(data_ptr.*, walker.writableRef(data_ptr), ctx);
                const extra_result = walker.extra(tag, datas[@intFromEnum(idx)].vector_store_elem.payload, ctx);
                return .{ .ok = operand_result.ok and extra_result.ok, .found = operand_result.found or extra_result.found };
            },
            // shuffle: NOT walked on purpose. Sema reserves the mask buffer (one u32 per result
            // element) at the payload and appends the operand Refs right after it, so the layout
            // is walkable - but admitting the operands lets a `@shuffle`/`@splat` var-crossing
            // body lower, and that lowering produces WRONG CODE (GP fault on the post-suspend
            // vector read; verified: the same shape without @shuffle passes, and the graceful
            // reject disappears the moment this arm is added). A silent miscompile is worse than
            // a loud decline, so stay in the generic else until the vector semantics of that
            // shape are actually implemented (tracked in docs/zpass-open-issues.md item 23).
            // Uncovered (with Ref extra or unknown: switch/aggregate/z_driver etc.):
            // conservatively skip the function (baseline-safe; coverage grows with probes).
            else => return .{ .ok = false, .found = false },
        }
    }
};

}

const RefWalker = Walker(*Sema);
/// Survey-phase read-only walker (find/verify only; replace structurally impossible).
const FindWalker = Walker(*const Sema);

// ==== Part 16: assert self-verification family ====
/// Assertion kit: AIR snapshot + rollback (lowerLeaf/lowerCompositor
/// restore the pre-lowering state on anything but success, leftover markers -> codegen
/// TODO with old semantics; orphaned mutations never leak - the institutional backstop
/// of the mutate-then-read-only principle).
/// Rollback boundary contract (silent-corruption backstop): every body handle in the pass is
/// a function-local BodyRef, so none outlives the lowering attempt that created it; restore
/// is the only length shrink in the pass, and any handle that ever did cross it trips
/// BodyRef.get's length check loud, in every build mode. Side maps are attempt-locals too;
/// globals are dropped explicitly by the caller (dropFrameKeys).
/// extra fully copied (including hidden-slot backfills and other in-place overwrite
/// slots; the main_block slot listed, restored together).
const ZSnapshot = struct {
    tags: []Air.Inst.Tag = &.{},
    datas: []Air.Inst.Data = &.{},
    extra: []u32 = &.{},

    fn capture(sema: *Sema) Zcu.SemaError!ZSnapshot {
        const gpa = sema.gpa;
        return .{
            .tags = try gpa.dupe(Air.Inst.Tag, sema.air_instructions.items(.tag)),
            .datas = try gpa.dupe(Air.Inst.Data, sema.air_instructions.items(.data)),
            .extra = try gpa.dupe(u32, sema.air_extra.items),
        };
    }
    fn restore(self: *const ZSnapshot, sema: *Sema) void {
        @memcpy(sema.air_instructions.items(.tag)[0..self.tags.len], self.tags);
        @memcpy(sema.air_instructions.items(.data)[0..self.datas.len], self.datas);
        sema.air_instructions.len = self.tags.len;
        @memcpy(sema.air_extra.items[0..self.extra.len], self.extra);
        sema.air_extra.shrinkRetainingCapacity(self.extra.len);
    }
    fn release(self: *ZSnapshot, sema: *Sema) void {
        const gpa = sema.gpa;
        gpa.free(self.tags);
        gpa.free(self.datas);
        gpa.free(self.extra);
        self.* = .{};
    }
};

/// Assertion (success-path-only check): (1) reference integrity (every
/// operand ref of reachable bodies lands on constants/args/body definitions - orphan
/// references caught on the spot); (2) zero marker residue in reachable bodies.
/// Dominance/SSA fine checks belong to the LLVM verifier. false = rollback + explicit
/// rejection (executed by the caller). switch arms v1 skipped (under-coverage
/// documented).
fn assertLowered(sema: *Sema) Zcu.SemaError!bool {
    const gpa = sema.gpa;
    const tags = sema.air_instructions.items(.tag);
    const extra_items = sema.air_extra.items;
    const main_idx = extra_items[@intFromEnum(Air.ExtraIndex.main_block)];
    if (main_idx + 1 >= extra_items.len) return false;
    const main_len: u32 = extra_items[main_idx];
    if (main_idx + 1 + main_len > extra_items.len) return false;
    const main_body: []const Air.Inst.Index = @ptrCast(extra_items[main_idx + 1 ..][0..main_len]);
    var bodies: std.ArrayListUnmanaged([]const Air.Inst.Index) = .empty;
    defer bodies.deinit(gpa);
    try bodies.append(gpa, main_body);
    var body_idx: usize = 0;
    // BFS worklist: bodies grows inside the loop, so the bound is re-read every round
    // (a for-range would snapshot the initial length).
    while (body_idx < bodies.items.len) : (body_idx += 1) {
        if (bodies.items.len > 1024) {
            return false;
        }
        for (bodies.items[body_idx]) |inst| {
            if (@intFromEnum(inst) >= tags.len) {
                return false;
            }
            // Expand switch arms (comp switch container; assertChildren fixed slots cannot
            // hold multiple arms).
            const inst_tag = tags[@intFromEnum(inst)];
            if (inst_tag == .switch_br or inst_tag == .loop_switch_br) {
                const switch_view = airViewOf(sema);
                const unwrapped_switch = switch_view.unwrapSwitch(inst);
                var case_iter = unwrapped_switch.iterateCases();
                while (case_iter.next()) |switch_case| {
                    if (bodies.items.len > 1024) return false;
                    try bodies.append(gpa, switch_case.body);
                }
                if (bodies.items.len > 1024) return false;
                try bodies.append(gpa, case_iter.elseBody());
                continue;
            }
            const children = assertChildren(sema, inst) orelse return false;
            if (children.count >= 1) try bodies.append(gpa, children.bodies[0]);
            if (children.count >= 2) try bodies.append(gpa, children.bodies[1]);
        }
    }
    var defined: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer defined.deinit(gpa);
    for (bodies.items) |body| { for (body) |inst| try defined.put(gpa, inst, {}); }
    // Emission-order DFS (order check: use-before-def in flat zones never reaches the
    // verifier, dying straight in codegen; legal AIR always defines first, violations
    // mean orphan/misordered emission. Structural references (br/repeat) check membership
    // only.
    var seen: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer seen.deinit(gpa);
    var walker = RefWalker{ .sema = sema };
    if (!(try assertEmitOrder(sema, main_body, &defined, &seen, &walker, 0))) return false;
    return true;
}

/// Nested-body decoding (read-only, zero mutation; null = out-of-bounds / bad shape;
/// switch arms v1 skipped, under-coverage documented).
const ZChildren = struct { count: usize, bodies: [2][]const Air.Inst.Index };
fn assertChildren(sema: *const Sema, inst: Air.Inst.Index) ?ZChildren {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const extra_items = sema.air_extra.items;
    const extra_len = extra_items.len;
    const inst_idx = @intFromEnum(inst);
    var children: ZChildren = .{ .count = 0, .bodies = undefined };
    switch (tags[inst_idx]) {
        .block, .loop => {
            const payload = datas[inst_idx].ty_pl.payload;
            if (payload >= extra_len) return null;
            const body_len: u32 = extra_items[payload];
            if (payload + 1 + body_len > extra_len) return null;
            children.bodies[0] = @ptrCast(extra_items[payload + 1 ..][0..body_len]);
            children.count = 1;
        },
        .dbg_inline_block => {
            const payload = datas[inst_idx].ty_pl.payload;
            if (payload + 1 >= extra_len) return null;
            const body_len: u32 = extra_items[payload + 1]; // {func, body_len}
            if (payload + 2 + body_len > extra_len) return null;
            children.bodies[0] = @ptrCast(extra_items[payload + 2 ..][0..body_len]);
            children.count = 1;
        },
        .cond_br => {
            const payload = datas[inst_idx].pl_op.payload;
            const view = airViewOf(sema);
            const cond_extra = view.extraData(Air.CondBr, payload);
            if (cond_extra.end + cond_extra.data.then_body_len + cond_extra.data.else_body_len > extra_len)
                return null;
            children.bodies[0] = @ptrCast(extra_items[cond_extra.end..][0..cond_extra.data.then_body_len]);
            children.bodies[1] = @ptrCast(
                extra_items[cond_extra.end + cond_extra.data.then_body_len ..][0..cond_extra.data.else_body_len],
            );
            children.count = 2;
        },
        .@"try", .try_cold => {
            const payload = datas[inst_idx].pl_op.payload;
            if (payload >= extra_len) return null;
            const body_len: u32 = extra_items[payload]; // Try{body_len}
            if (payload + 1 + body_len > extra_len) return null;
            children.bodies[0] = @ptrCast(extra_items[payload + 1 ..][0..body_len]);
            children.count = 1;
        },
        .try_ptr, .try_ptr_cold => {
            const payload = datas[inst_idx].pl_op.payload;
            if (payload + 1 >= extra_len) return null;
            const body_len: u32 = extra_items[payload + 1]; // TryPtr{ptr, body_len}
            if (payload + 2 + body_len > extra_len) return null;
            children.bodies[0] = @ptrCast(extra_items[payload + 2 ..][0..body_len]);
            children.count = 1;
        },
        else => {},
    }
    return children;
}

/// True emission-order DFS (codegen translates in order straight through, defs must
/// come first; always holds for legal AIR).
/// seen monotonically never cleared (terminators/labels don't clear: emitting needs only
/// computed values to not crash; true dominance violations go to the verifier).
/// Structural references (br/repeat) check only full-set members (non-values, no null
/// risk).
fn assertEmitOrder(
    sema: *Sema,
    body: []const Air.Inst.Index,
    full: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    seen: *std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    walker: *RefWalker,
    depth: u32,
) Zcu.SemaError!bool {
    if (depth > 32) return false;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    for (body) |inst| {
        const inst_idx = @intFromEnum(inst);
        if (inst_idx >= tags.len) return false;
        const tag = tags[inst_idx];
        switch (tag) {
            .z_yield, .z_task, .z_task_ty, .z_spawn, .z_resume, .z_cancel, .@"z_call" => {
                log.debug("zassert: residual marker {s} %{}", .{ @tagName(tag), inst_idx });
                return false;
            },
            else => {},
        }
        if (tag == .br) {
            const block_inst = datas[inst_idx].br.block_inst;
            if (!full.contains(block_inst)) {
                return false;
            }
        } else if (tag == .repeat) {
            const loop_inst = datas[inst_idx].repeat.loop_inst;
            if (!full.contains(loop_inst)) {
                return false;
            }
        }
        const outcome = try walker.visit(inst, .{ .verify = seen });
        if (!outcome.ok) {
            log.debug("zassert: dangling/out-of-order use at {s} %{}", .{ @tagName(tag), inst_idx });
            return false;
        }
        try seen.put(sema.gpa, inst, {});
        // Expand switch arms (comp switch container; assertChildren fixed slots cannot hold
        // multiple arms).
        if (tag == .switch_br or tag == .loop_switch_br) {
            const switch_view = airViewOf(sema);
            const unwrapped_switch = switch_view.unwrapSwitch(inst);
            var case_iter = unwrapped_switch.iterateCases();
            while (case_iter.next()) |switch_case| {
                if (!(try assertEmitOrder(sema, switch_case.body, full, seen, walker, depth + 1))) return false;
            }
            if (!(try assertEmitOrder(sema, case_iter.elseBody(), full, seen, walker, depth + 1))) return false;
            continue;
        }
        const children = assertChildren(sema, inst) orelse return false;
        for (0..children.count) |k| {
            if (!(try assertEmitOrder(sema, children.bodies[k], full, seen, walker, depth + 1))) return false;
        }
    }
    return true;
}

// ==== Part 17: drive/expand/spawn/marker machinery ====
/// Rollback hygiene: drop this function's frame registration (template keys go too;
/// layouts belong to rejected bodies, never reused downstream).
fn dropFrameKeys(pt: Zcu.PerThread, func_index: InternPool.Index) void {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    _ = zcu.frame_ty_of.swapRemove(func_index);
    const owner_nav = ip.indexToKey(func_index).func.owner_nav;
    _ = zcu.frame_ty_of.swapRemove(@enumFromInt(@intFromEnum(owner_nav)));
}

/// CFG survey - recursive body-tree walk (observes only, never decides; emission changes
/// zero behavior). Runs before all gates and synthesis (REJECT bodies covered too),
/// taking Sema's original bodies as input (zero appends at survey time, extra slice
/// borrows stable; every record is an index, naturally immune to reallocation). Outputs
/// body membership + suspend point table (inputs to the segment split / loop structure
/// gate; `suspendInLoopBody` = the loop criterion). Unknown shapes always
/// yield complete=false (loud, never skipping functions); OOM propagates upward. Trust
/// layering: body-level slices hand-guarded (fits); switch internals reuse upstream
/// battle-tested iterators (unwrapSwitch/CaseIterator, isomorphic with print+Liveness);
/// cond trailing confirmed via Sema emission as an Index table (zirCondBr appends
/// instructions.items []Index; Air.zig's Ref note is loose wording), read directly as
/// Index; flat self-audit at the end (any z_yield slipping the net means incomplete,
/// guarding against walker blind spots).
///
/// Nested split emission (split-in-place). Input = the survey tree (body membership +
/// suspend points,
/// position-immune); never re-scans AIR. Splits only directly-containing bodies: head
/// ends in place with `store pc=R + ret.yielded`, tail (with the original arm-tail ret)
/// moves to a top-level R; a kept original ret at the R tail is a merge (self-terminating
/// inside the arm - forced by the cond-noreturn dual-arm inline shape, no M, no
/// redistribution, no merge blocks). Multiple suspends split iteratively (an R containing
/// later points still ends store+ret). Invariant: splitting only adds dispatch-table
/// rows + reorders body indices, never changing any value's def/use membership
/// semantics - whatever spills still spills (only the segment numbers become suspend
/// ordinals, see segOf); so segmentation decouples from spill: spill logic untouched
/// line by line, only the segment-number source changes (pos/yields -> survey suspend
/// ordinals).
const CfgSurvey = struct {
    const Slot = enum { main, block_body, loop_body, then_body, else_body, try_body,
        case_body, switch_else, inline_body };
    const BodyInfo = struct { owner: ?Air.Inst.Index, slot: Slot, aux_data: u32, loop_depth: u32, len: u32 };
    const YieldSite = struct { inst: Air.Inst.Index, body: u32, pos: u32 };

    bodies: std.ArrayListUnmanaged(BodyInfo) = .empty,
    body_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    yields: std.ArrayListUnmanaged(YieldSite) = .empty,
    /// Instruction count at survey time. Everything Sema emitted is below this line;
    /// lowering's own appends are above it (see isLive).
    orig_inst_count: u32 = 0,
    complete: bool = true,
    /// First downgrade reason (sticky; resident for forensics).
    reason: Reason = .none,
    const Reason = enum { none, nest_depth, fits_block, fits_cond, fits_try, fits_tryptr, fits_inline, audit };

    fn deinit(self: *CfgSurvey, gpa: std.mem.Allocator) void {
        self.bodies.deinit(gpa);
        self.body_of.deinit(gpa);
        self.yields.deinit(gpa);
    }

    /// Downgrade (first-cause sticky + loud).
    fn mark(self: *CfgSurvey, reason: Reason) void {
        if (self.reason == .none) self.reason = reason;
        self.complete = false;
    }

    /// Body-level bounds guard (start+len stays inside total).
    fn fits(total: usize, start: usize, len: u32) bool {
        const body_len: usize = len;
        return start <= total and body_len <= total - start;
    }

    /// Any suspend landing directly inside a loop body (loop structure-gate input; in-arm
    // suspends - then/else/block - taken over by the existing splice, loops merely
    /// their ancestors, never constituting direct-hang rejection; the survey only
    /// records, never decides).
    fn suspendInLoopBody(self: *const CfgSurvey) bool {
        for (self.yields.items) |yield_pos| {
            if (self.bodies.items[yield_pos.body].slot == .loop_body) return true;
        }
        return false;
    }

    /// True when `inst` is a live instruction: a member of a walked body, or an index
    /// appended by lowering itself (frame material, resume heads, ret copies). Sema's
    /// instruction table is append-only: a superseded Sema-era index survives as an
    /// abandoned slot whose Data is stale and which is not a member of any body. A flat
    /// scan over the index range must skip those (visiting one can fabricate a reference
    /// to a live instruction from undefined payload), while still visiting lowering's own
    /// synthesized instructions - they are real and must receive slot rewrites too.
    fn isLive(self: *const CfgSurvey, inst: Air.Inst.Index) bool {
        if (self.body_of.contains(inst)) return true;
        return @intFromEnum(inst) >= self.orig_inst_count;
    }

    fn run(
        self: *CfgSurvey,
        sema: *const Sema,
        func_index: InternPool.Index,
        main_body: []const Air.Inst.Index,
    ) Zcu.SemaError!void {
        const gpa = sema.gpa;
        self.orig_inst_count = @intCast(sema.air_instructions.len);
        try self.bodies.append(gpa, .{
            .owner = null, .slot = .main, .aux_data = 0, .loop_depth = 0,
            .len = @intCast(main_body.len),
        });
        try self.walkBody(sema, 0, main_body, 0, 0);
        // Self-audit: every flat z_yield must be tabled (slipping the net = walker blind
        // spot).
        const tags = sema.air_instructions.items(.tag);
        for (tags, 0..) |tag, i| {
            if (tag != .z_yield) continue;
            const yield_inst: Air.Inst.Index = @enumFromInt(i);
            var seen = false;
            for (self.yields.items) |yield_pos| {
                if (yield_pos.inst == yield_inst) { seen = true; break; }
            }
            if (!seen) self.mark(.audit);
        }
        log.debug(
            "cfg survey: func={} bodies={} yields={} in_loopbody={} complete={} reason={s}",
            .{
                func_index, self.bodies.items.len, self.yields.items.len, self.suspendInLoopBody(),
                self.complete, @tagName(self.reason),
            },
        );
        // In-arm tag forensics (arm assembly input: whether tail has ret / inner call
        // pending; resident, zero behavior).
        // Container forensics (structure-gate input: cond direct-container membership +
        // top-level main layout; outputs only when suspends exist).
        for (self.yields.items) |yield_pos| {
            const body_info = self.bodies.items[yield_pos.body];
            const owner = body_info.owner orelse continue;
            if (tags[@intFromEnum(owner)] != .cond_br) continue;
            const owner_body_idx = self.body_of.get(owner) orelse continue;
            const cond_body_info = self.bodies.items[owner_body_idx];
            if (owner_body_idx == 0) continue; // main already dumped
            const body_owner_inst = cond_body_info.owner orelse continue;
            if (tags[@intFromEnum(body_owner_inst)] != .block) {
                continue;
            }
        }
    }

    fn addBody(
        self: *CfgSurvey,
        sema: *const Sema,
        owner: Air.Inst.Index,
        slot: Slot,
        aux_data: u32,
        loop_depth: u32,
        child: []const Air.Inst.Index,
        nest_depth: u32,
    ) Zcu.SemaError!void {
        const gpa = sema.gpa;
        const body_id: u32 = @intCast(self.bodies.items.len);
        try self.bodies.append(gpa, .{
            .owner = owner, .slot = slot, .aux_data = aux_data,
            .loop_depth = loop_depth, .len = @intCast(child.len),
        });
        try self.walkBody(sema, body_id, child, loop_depth, nest_depth + 1);
    }

    fn walkBody(
        self: *CfgSurvey,
        sema: *const Sema,
        body_id: u32,
        body: []const Air.Inst.Index,
        loop_depth: u32,
        nest_depth: u32,
    ) Zcu.SemaError!void {
        if (nest_depth > 64) { self.mark(.nest_depth); return; }
        const gpa = sema.gpa;
        const tags = sema.air_instructions.items(.tag);
        const datas = sema.air_instructions.items(.data);
        const extra = sema.air_extra.items;
        const view = airViewOf(sema);
        for (body, 0..) |inst, pos| {
            try self.body_of.put(gpa, inst, body_id);
            const tag = tags[@intFromEnum(inst)];
            if (tag == .z_yield) try self.yields.append(gpa, .{
                .inst = inst, .body = body_id, .pos = @intCast(pos),
            });
            switch (tag) {
                .block, .loop => {
                    const payload = datas[@intFromEnum(inst)].ty_pl.payload;
                    const block_extra = view.extraData(Air.Block, payload);
                    if (!fits(extra.len, block_extra.end, block_extra.data.body_len)) {
                        self.mark(.fits_block);
                        continue;
                    }
                    const child_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
                    const child_depth = if (tag == .loop) loop_depth + 1 else loop_depth;
                    const slot: Slot = if (tag == .loop) .loop_body else .block_body;
                    try self.addBody(sema, inst, slot, 0, child_depth, child_body.get(), nest_depth);
                },
                .cond_br => {
                    const payload = datas[@intFromEnum(inst)].pl_op.payload;
                    const cond_extra = view.extraData(Air.CondBr, payload);
                    const then_len = cond_extra.data.then_body_len;
                    const else_len = cond_extra.data.else_body_len;
                    if (!fits(extra.len, cond_extra.end, then_len) or !fits(
                        extra.len, @as(usize, cond_extra.end) + then_len, else_len))
                    {
                        self.mark(.fits_cond);
                        continue;
                    }
                    // trailing confirmed via emission as an Index table (not Ref); read
                    // directly through a validated handle.
                    const then_arm = borrowBody(sema, cond_extra.end, then_len);
                    const else_arm = borrowBody(sema, cond_extra.end + then_len, else_len);
                    try self.addBody(sema, inst, .then_body, 0, loop_depth, then_arm.get(), nest_depth);
                    try self.addBody(sema, inst, .else_body, 0, loop_depth, else_arm.get(), nest_depth);
                },
                .@"try", .try_cold => {
                    const payload = datas[@intFromEnum(inst)].pl_op.payload;
                    const try_extra = view.extraData(Air.Try, payload);
                    if (!fits(extra.len, try_extra.end, try_extra.data.body_len)) { self.mark(.fits_try); continue; }
                    const child_body = borrowBody(sema, try_extra.end, try_extra.data.body_len);
                    try self.addBody(sema, inst, .try_body, 0, loop_depth, child_body.get(), nest_depth);
                },
                .try_ptr, .try_ptr_cold => {
                    const payload = datas[@intFromEnum(inst)].pl_op.payload;
                    const try_ptr_extra = view.extraData(Air.TryPtr, payload);
                    if (!fits(extra.len, try_ptr_extra.end, try_ptr_extra.data.body_len)) { self.mark(.fits_tryptr); continue; }
                    const child_body = borrowBody(sema, try_ptr_extra.end, try_ptr_extra.data.body_len);
                    try self.addBody(sema, inst, .try_body, 0, loop_depth, child_body.get(), nest_depth);
                },
                .switch_br, .loop_switch_br => {
                    const unwrapped_switch = view.unwrapSwitch(inst);
                    var case_iter = unwrapped_switch.iterateCases();
                    while (case_iter.next()) |switch_case| {
                        try self.addBody(sema, inst, .case_body, switch_case.idx, loop_depth, bodyRefOf(sema, switch_case.body).get(), nest_depth);
                    }
                    try self.addBody(sema, inst, .switch_else, 0, loop_depth, bodyRefOf(sema, case_iter.elseBody()).get(), nest_depth);
                },
                .dbg_inline_block => {
                    const payload = datas[@intFromEnum(inst)].ty_pl.payload;
                    const inline_extra = view.extraData(Air.DbgInlineBlock, payload);
                    if (!fits(extra.len, inline_extra.end, inline_extra.data.body_len)) { self.mark(.fits_inline); continue; }
                    const child_body = borrowBody(sema, inline_extra.end, inline_extra.data.body_len);
                    try self.addBody(sema, inst, .inline_body, 0, loop_depth, child_body.get(), nest_depth);
                },
                else => {},
            }
        }
    }
};

/// Expand top-level z_resume/z_cancel one by one in plain fns (caller-side drive shared;
/// cancel sets canceling + skips already-set branches, spec section 5.5). Yield-value
/// materialization on the callee side left for later implementation, so leaves with
/// cross-block uses of z_yield are still skipped by lowerLeaf - deny reuse).
/// The task operand only has to be a `*@Task()` value: the actor address is read back
/// from the task head (the spawn expansion stored it there), so the spawn may live in any
/// function and the operand may arrive from a local, a container or a parameter.
/// Per-marker independent; any ill-fitting step skips that marker (residue -> codegen
/// TODO, baseline behavior).
fn expandDrive(pt: Zcu.PerThread, sema: *Sema) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var skipped: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer skipped.deinit(gpa);
    while (true) {
        // Each round rewrites the AIR, and the next round's search reads it. Checking here,
        // rather than once at the end, means a rewrite that left a body pointing outside
        // itself is reported instead of being walked.
        verifyLoweredAir(sema);
        // Live read per round (each round rewrites the AIR; a bound slice would dangle
        // past the first expansion - R5).
        const target = findUnskipped(sema, .drive, &skipped);
        const marker = target orelse return;
        const is_cancel = tagOf(sema, marker) == .z_cancel;
        const ok = if (is_cancel) try expandCancelOne(pt, sema, marker)
            else try expandResumeOne(pt, sema, marker);
        if (!ok) {
            try skipped.put(gpa, marker, {});
        }
    }
}

/// resume/cancel share drive decode results (all owned/value copies).
const DriveDecode = struct {
    task_ref: Air.Inst.Ref,
    arg_ref: Air.Inst.Ref,
    state_union_ty: Type,
    tag_ty: Type,
    result_ty: Type,
    task_size: u64,
    entry_ty: Type, // Erased actor pointer (task field 3, spawn-written)
    marker_loc: MarkerLoc, // Driver block nesting: marker membership (body/cond arm) +
    // position
};

/// Decode the drive chain (shared by resume/cancel; marker void + Bin{t,arg}). true on
/// success (out valid); false on shape mismatch (caller skips, leftover markers preserve
/// the baseline). Convention: decode time read-only (appends may reallocate).
fn decodeDriveChain(
    pt: Zcu.PerThread,
    sema: *Sema,
    marker: Air.Inst.Index,
    out: *DriveDecode,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const view = airViewOf(sema);
    // Decode reads stay live per use (tagOf/dataOf re-derive the slice; no bound
    // slice spans statements here - R5).

    // -- decode time (read-only, no appends) --
    // marker: void; Bin{t, arg} (Sema already coerced arg to ResumeArg).
    const marker_payload = dataOf(sema, marker).ty_pl.payload;
    const task_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[marker_payload]);
    const arg_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[marker_payload + 1]);
    // The operand's own type carries the whole driver input set (Sema types it
    // `*@Task()`): the task type names the frame offset, the state union (tag + result
    // payload) and the reserved entry field that the spawn expansion filled with the
    // erased actor address. Nothing else needs to be in scope, so a task may arrive from a
    // local, a container element or a parameter (the same `@Task()` type is shared by
    // every actor of a given signature, hence the entry rather than a type lookup).
    const task_ptr_ty = view.typeOf(task_ref, ip);
    if (task_ptr_ty.zigTypeTag(zcu) != .pointer) return false;
    const task_ty = task_ptr_ty.childType(zcu);
    // Measure Task (state union field 2; tag order running0/yielded1/resuming2/done3,
    // same as ztask.zig).
    try task_ty.resolveFields(pt);
    const task_size = task_ty.abiSizeSema(pt) catch return false;
    const task_struct = zcu.typeToStruct(task_ty) orelse return false;
    if (task_struct.field_types.len <= z_task_field_entry) return false;
    const state_union_ty = Type.fromInterned(task_struct.field_types.get(ip)[z_task_field_state]);
    if (state_union_ty.zigTypeTag(zcu) != .@"union") return false;
    const tag_ty = state_union_ty.unionTagType(zcu) orelse return false;
    const result_ty = state_union_ty.unionFieldTypeByIndex(z_state_done, zcu);
    const entry_ty = task_ty.fieldType(@as(usize, z_task_field_entry), zcu);
    // Locate marker membership (main top level + block/loop nesting; decode-time
    // read-only, positions authoritative).
    const marker_loc = locateMarkerBody(sema, marker) orelse return false;
    out.* = .{
        .task_ref = task_ref,
        .arg_ref = arg_ref,
        .state_union_ty = state_union_ty,
        .tag_ty = tag_ty,
        .result_ty = result_ty,
        .task_size = task_size,
        .entry_ty = entry_ty,
        .marker_loc = marker_loc,
    };
    return true;
}

/// Synthesize drive (shared by resume/cancel): state set to .resuming + arg into slot +
/// frame/result derivation + actor re-call + yielded/done native if. Return exp (the
/// caller handles splice + marker). All inputs value-copied through DriveDecode (the
/// entry type rides along; the entry itself is loaded at emission time).
/// Shape failures (theoretically unreachable, decode already verified) return null.
fn driveActorInner(
    pt: Zcu.PerThread,
    sema: *Sema,
    decode: *const DriveDecode,
) Zcu.SemaError!?std.ArrayListUnmanaged(Air.Inst.Index) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const task_ref = decode.task_ref;
    const arg_ref = decode.arg_ref;
    const state_union_ty = decode.state_union_ty;
    const tag_ty = decode.tag_ty;
    const result_ty = decode.result_ty;
    const task_size = decode.task_size;
    const entry_ty = decode.entry_ty;
    const view = airViewOf(sema);

    // -- synthesis time (appends; re-fetch reads, index writes) --
    const usize_ty = Type.fromInterned(.usize_type);
    const bytes_ptr_ref = Air.internedToRef((try pt.ptrType(.{
        .child = .u8_type, .flags = .{ .size = .many },
    })).toIntern());
    const state_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(state_union_ty)).toIntern());
    const result_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(result_ty)).toIntern());
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_null_ref = Air.internedToRef((try pt.nullValue(
        try pt.optionalType(anyopaque_ptr_ty.toIntern()),
    )).toIntern());
    const frame_off_ref = Air.internedToRef((try pt.intValue(usize_ty, task_size)).toIntern());
    const resuming_tag = try actorFieldRef(pt, tag_ty, z_state_resuming);
    const yielded_tag = try actorFieldRef(pt, tag_ty, z_state_yielded);
    const done_tag = try actorFieldRef(pt, tag_ty, z_state_done);
    const canceled_tag = try actorFieldRef(pt, tag_ty, z_state_canceled);
    const actor_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return null;
        break :blk Type.fromInterned(zcu.z_actor_ret_ty);
    };
    const actor_yielded_ref = try actorFieldRef(pt, actor_ty, z_actor_yielded);
    // Zero-width ResumeArg (void/struct{}) has no payload to store; set only the tag
    // (LLVM has nothing to move).
    const arg_ty = view.typeOf(arg_ref, ip);
    const need_arg_payload = (arg_ty.abiSizeSema(pt) catch return null) != 0;

    var writer = LowerWriter{ .sema = sema };
    var synthesized: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    // drive guard (spec sections 4/6.1 pairing invariant, fail-fast): resume admits only
    // .yielded states; cancel admits only .yielded states (already-set skip branches live
    // outside, see expandCancelOne). Everything else
    // (.running/.resuming/.done/.canceled) -> safety panic (.reached_unreachable).
    // Synthesize a safetyPanic call, not a bare .unreach: bare .unreach is only an
    // `unreachable` instruction at the LLVM layer (llvm.zig airUnreach) with no panic
    // call - LLVM keeps the panic path only on seeing `call panic; unreachable`; pure
    // unreach blocks may be pruned as unreachable (guard probes prove by passing:
    // terminal re-drives landing in pure unreach blocks get silently skipped).
    // Isomorphic with Sema.zirUnreachable: safetyPanic(.reached_unreachable) when
    // wantSafety. Official semantics: Debug/ReleaseSafe -> panic; ReleaseFast/ReleaseSmall
    // -> bare .unreach (zero cost, UB). The pass layer has no Block (no want_safety
    // override); decide by function-level optimizeMode (@setRuntimeSafety fine-grained
    // override not yet supported, see Sema.wantSafety). t is *Task: state_p taken straight
    // through field 2 (the drive side knows the Task type, no side table needed).
    // Official-semantics gate: synthesize panic calls only in safety mode (isomorphic
    // with Sema.analyzeUnreachable conditions).
    const want_safety = switch (zcu.optimizeMode()) {
        .Debug, .ReleaseSafe => true,
        .ReleaseFast, .ReleaseSmall => false,
    };
    const guard_state_ptr = try writer.appendFieldPtr(state_ptr_ref, task_ref, z_task_field_state);
    try synthesized.append(gpa, guard_state_ptr);
    const guard_state_value = try writer.appendLoad(Air.internedToRef(state_union_ty.toIntern()), guard_state_ptr.toRef());
    try synthesized.append(gpa, guard_state_value);
    const guard_tag_idx = try writer.appendInstIndex(.{ .tag = .get_union_tag, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(tag_ty.toIntern()), .operand = guard_state_value.toRef(),
    } } });
    try synthesized.append(gpa, guard_tag_idx);
    const guard_is_yielded = try writer.appendCmpEq(guard_tag_idx.toRef(), yielded_tag);
    try synthesized.append(gpa, guard_is_yielded);
    const guard_block = try writer.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    // Bad arm: safety panic call (reached_unreachable) + unreach sealing the tail -
    // isomorphic with Sema.zirUnreachable (safetyPanic when wantSafety; llvm.zig
    // airUnreach confirms a bare .unreach is only an `unreachable` instruction with no
    // panic call, prunable by LLVM). panic_fn taken from builtin
    // (ensureMemoizedStateUpToDate called straight from the pass layer, equivalent to
    // Sema.getPanicIdFunc's inner half; declareDependency is a no-op off-incremental, so
    // skipped); .call hand-synthesized (0 args, actor re-call isomorphic appendInstIndex
    // written directly, no Block needed).
    const guard_panic_call: ?Air.Inst.Index = blk: {
        if (!want_safety) break :blk null;
        if (!zcu.backendSupportsFeature(.panic_fn)) break :blk null;
        try pt.ensureMemoizedStateUpToDate(.panic);
        const panic_fn_idx = zcu.builtin_decl_values.get(.@"panic.reachedUnreachable");
        if (panic_fn_idx == .none) break :blk null;
        switch (sema.owner.unwrap()) {
            .func => |owner_func| ip.funcSetHasErrorTrace(owner_func, true),
            else => {},
        }
        try zcu.ensureFuncBodyAnalysisQueued(ip.unwrapCoercedFunc(panic_fn_idx));
        const call_pay = try sema.addExtra(Air.Call{ .args_len = 0 });
        break :blk try writer.appendInstIndex(.{ .tag = .call, .data = .{ .pl_op = .{
            .operand = Air.internedToRef(panic_fn_idx), .payload = call_pay,
        } } });
    };
    const guard_unreach_idx = try writer.appendInstIndex(.{ .tag = .unreach, .data = .{ .no_op = {} } });
    const guard_join_br = try writer.appendBr(guard_block, .void_value);
    const guard_cond_br = if (guard_panic_call) |panic_call|
        try writer.appendCondBr(guard_is_yielded.toRef(), &.{ guard_join_br }, &.{ panic_call, guard_unreach_idx })
    else
        try writer.appendCondBr(guard_is_yielded.toRef(), &.{ guard_join_br }, &.{ guard_unreach_idx });
    {
        const guard_block_extra = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{guard_cond_br}));
        setPayload(sema, guard_block, guard_block_extra);
    }
    try synthesized.append(gpa, guard_block);
    // Set state to .resuming (transient; rewritten to yielded/done by ActorRet after the
    // re-call returns).
    const state_ptr_idx = try writer.appendFieldPtr(state_ptr_ref, task_ref, z_task_field_state);
    try synthesized.append(gpa, state_ptr_idx);
    const resume_state_idx = try writer.appendSetUnionTag(state_ptr_idx.toRef(), resuming_tag);
    try synthesized.append(gpa, resume_state_idx);
    if (need_arg_payload) {
        const payload_ptr_idx = try writer.appendInstIndex(.{
            .tag = .struct_field_ptr_index_2, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(arg_ty)).toIntern()),
            .operand = state_ptr_idx.toRef(),
        } } });
        const arg_store_idx = try writer.appendStore(payload_ptr_idx.toRef(), arg_ref);
        try synthesized.appendSlice(gpa, &.{ payload_ptr_idx, arg_store_idx });
    }
    // Derive frame (task base + sizeT; frame_ty irrelevant, Task size self-sufficient).
    const task_bytes_idx = try writer.appendBitcast(bytes_ptr_ref, task_ref);
    try synthesized.append(gpa, task_bytes_idx);
    const frame_bytes_idx = try writer.appendInstIndex(.{ .tag = .ptr_add, .data = .{ .ty_pl = .{
        .ty = bytes_ptr_ref,
        .payload = try sema.addExtra(Air.Bin{ .lhs = task_bytes_idx.toRef(), .rhs = frame_off_ref }),
    } } });
    try synthesized.append(gpa, frame_bytes_idx);
    const frame_ptr_idx = try writer.appendBitcast(anyopaque_ptr_ref, frame_bytes_idx.toRef());
    try synthesized.append(gpa, frame_ptr_idx);
    // result slot (same shape as spawn: void passes typed null; non-void takes the
    // state.done payload).
    const result_ref: Air.Inst.Ref = if (result_ty.toIntern() == .void_type) opt_anyopaque_null_ref else blk: {
        const result_ptr_idx = try writer.appendInstIndex(.{
            .tag = .struct_field_ptr_index_3, .data = .{ .ty_op = .{
            .ty = result_ptr_ref, .operand = state_ptr_idx.toRef(),
        } } });
        try synthesized.append(gpa, result_ptr_idx);
        const result_any_ptr = try writer.appendBitcast(anyopaque_ptr_ref, result_ptr_idx.toRef());
        try synthesized.append(gpa, result_any_ptr);
        const wrapped_optional = try writer.appendWrapOptional(
            Air.internedToRef((try pt.optionalType(anyopaque_ptr_ty.toIntern())).toIntern()),
            result_any_ptr.toRef(),
        );
        try synthesized.append(gpa, wrapped_optional);
        break :blk wrapped_optional.toRef();
    };
    // Re-call the actor through the entry the spawn expansion stored. The callee is a
    // runtime value here, so the call carries only the ABI triple: an actor's leading
    // user params live in the frame (the spawn/z_call first entry stores them there) and
    // the ABI narrowing dropped them from the prototype, hence the erased entry type
    // (`is_z_fn` false: no skipping, three args exactly).
    const entry_ptr_idx = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(entry_ty)).toIntern()),
        task_ref,
        z_task_field_entry,
    );
    try synthesized.append(gpa, entry_ptr_idx);
    const entry_val_idx = try writer.appendLoad(Air.internedToRef(entry_ty.toIntern()), entry_ptr_idx.toRef());
    try synthesized.append(gpa, entry_val_idx);
    const call_pay = try sema.addExtra(Air.Call{ .args_len = 3 });
    try sema.air_extra.ensureUnusedCapacity(gpa, 3);
    sema.air_extra.appendAssumeCapacity(@intFromEnum(task_ref));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(frame_ptr_idx.toRef()));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(result_ref));
    const recall_idx = try writer.appendInstIndex(.{ .tag = .call, .data = .{ .pl_op = .{
        .operand = entry_val_idx.toRef(), .payload = call_pay,
    } } });
    try synthesized.append(gpa, recall_idx);
    // State branch (Sema native-if isomorphic: outer + dual-arm br, EXP-B spawn0 case
    // discipline).
    const is_yielded_idx = try writer.appendCmpEq(recall_idx.toRef(), actor_yielded_ref);
    try synthesized.append(gpa, is_yielded_idx);
    const outer_block_idx = try writer.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    try synthesized.append(gpa, outer_block_idx);
    const yielded_state_idx = try writer.appendSetUnionTag(state_ptr_idx.toRef(), yielded_tag);
    const yield_br_idx = try writer.appendBr(outer_block_idx, .void_value);
    // Translate the done finale (spec section 5.5: @cancel = set-bit + @resume, all state
    // switching inside @resume - when the actor returns .done check task.canceling:
    // true = driven by a cancel request (rollback or cooperative finale) -> .canceled;
    // false = natural completion -> .done). canceling bit = Task field 1 (bool;
    // meta0/state2, same order as ztask.zig, isomorphic with expandCancelOne).
    const bool_ty = Type.fromInterned(.bool_type);
    const cancel_ptr_idx = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        task_ref,
        z_task_field_canceling,
    );
    const is_canceling_idx = try writer.appendLoad(Air.internedToRef(bool_ty.toIntern()), cancel_ptr_idx.toRef());
    const canceled_state_idx = try writer.appendSetUnionTag(state_ptr_idx.toRef(), canceled_tag);
    const done_state_idx = try writer.appendSetUnionTag(state_ptr_idx.toRef(), done_tag);
    // Nested native if: actor done -> (canceling ? canceled : done). Both then/else br to
    // join.
    const done_block_idx = try writer.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    const done_then_br_idx = try writer.appendBr(done_block_idx, .void_value);
    const done_else_br_idx = try writer.appendBr(done_block_idx, .void_value);
    const done_cond_idx = try writer.appendCondBr(
        is_canceling_idx.toRef(), &.{ canceled_state_idx, done_then_br_idx },
        &.{ done_state_idx, done_else_br_idx },
    );
    {
        const done_block_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{done_cond_idx}));
        setPayload(sema, done_block_idx, done_block_pay);
    }
    const done_br_idx = try writer.appendBr(outer_block_idx, .void_value);
    const outer_cond_idx = try writer.appendCondBr(
        is_yielded_idx.toRef(), &.{ yielded_state_idx, yield_br_idx },
        &.{ cancel_ptr_idx, is_canceling_idx, done_block_idx, done_br_idx },
    );
    {
        const outer_block_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{outer_cond_idx}));
        setPayload(sema, outer_block_idx, outer_block_pay);
    }
    // Hand drive synthesis products to the caller (exp ownership transfers, never deinit).
    return synthesized;
}

/// Owner-body locate result (owner null = main; arm = body membership: whole body or some
/// cond arm).
const Arm = enum { body, then_body, else_body };
const MarkerLoc = struct { owner: ?Air.Inst.Index, arm: Arm, pos: usize };

const MarkerKind = enum { drive, spawn };
fn wantMarkTag(marker_kind: MarkerKind, inst_tag: Air.Inst.Tag) bool {
    return switch (marker_kind) {
        .drive => inst_tag == .z_resume or inst_tag == .z_cancel,
        .spawn => inst_tag == .z_spawn,
    };
}

/// Recursively DFS for the first unskipped marker (main + block/loop bodies + cond both
/// arms; switch-arm payload multi-branches stay out for now (residue preserves the
/// baseline); depth capped at 8, conservatively stopping past the cap. Read-only, no
/// appends, borrowing safe.
fn findUnskipped(
    sema: *Sema,
    marker_kind: MarkerKind,
    skipped: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
) ?Air.Inst.Index {
    const main_body = bodyRefOf(sema, airViewOf(sema).getMainBody());
    return findUnskippedRec(sema, main_body.get(), marker_kind, skipped, 0);
}

fn findUnskippedRec(
    sema: *Sema,
    body: []const Air.Inst.Index,
    marker_kind: MarkerKind,
    skipped: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    depth: usize,
) ?Air.Inst.Index {
    if (depth > 8) return null;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    for (body) |inst| {
        const inst_tag = tags[@intFromEnum(inst)];
        if (wantMarkTag(marker_kind, inst_tag) and !skipped.contains(inst)) return inst;
        if (inst_tag == .block or inst_tag == .loop) {
            const block_extra = view.extraData(Air.Block, datas[@intFromEnum(inst)].ty_pl.payload);
            const child_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
            if (findUnskippedRec(sema, child_body.get(), marker_kind, skipped, depth + 1)) |found| return found;
        } else if (inst_tag == .cond_br) {
            const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(inst)].pl_op.payload);
            const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            if (findUnskippedRec(sema, then_body.get(), marker_kind, skipped, depth + 1)) |found| return found;
            const else_body = borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
            if (findUnskippedRec(sema, else_body.get(), marker_kind, skipped, depth + 1)) |found| return found;
        }
    }
    return null;
}

fn locateMarkerBody(sema: *Sema, target: Air.Inst.Index) ?MarkerLoc {
    var main_scan = bodyRefOf(sema, airViewOf(sema).getMainBody()).cursor();
    while (main_scan.next()) |inst| {
        if (inst == target) return .{ .owner = null, .arm = .body, .pos = main_scan.pos - 1 };
    }
    return locateMarkerRec(sema, bodyRefOf(sema, airViewOf(sema).getMainBody()).get(), target, 0);
}

fn locateMarkerRec(
    sema: *Sema,
    body: []const Air.Inst.Index,
    target: Air.Inst.Index,
    depth: usize,
) ?MarkerLoc {
    if (depth > 8) return null;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    for (body) |inst| {
        const inst_tag = tags[@intFromEnum(inst)];
        if (inst_tag != .block and inst_tag != .loop and inst_tag != .cond_br) continue;
        if (inst_tag == .cond_br) {
            const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(inst)].pl_op.payload);
            const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            var then_scan = then_body.cursor();
            while (then_scan.next()) |member| {
                if (member == target) return .{ .owner = inst, .arm = .then_body, .pos = then_scan.pos - 1 };
            }
            if (locateMarkerRec(sema, then_body.get(), target, depth + 1)) |found| return found;
            const else_body = borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
            var else_scan = else_body.cursor();
            while (else_scan.next()) |member| {
                if (member == target) return .{ .owner = inst, .arm = .else_body, .pos = else_scan.pos - 1 };
            }
            if (locateMarkerRec(sema, else_body.get(), target, depth + 1)) |found| return found;
            continue;
        }
        const block_extra = view.extraData(Air.Block, datas[@intFromEnum(inst)].ty_pl.payload);
        const child_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
        var child_scan = child_body.cursor();
        while (child_scan.next()) |member| {
            if (member == target) return .{ .owner = inst, .arm = .body, .pos = child_scan.pos - 1 };
        }
        if (locateMarkerRec(sema, child_body.get(), target, depth + 1)) |found| return found;
    }
    return null;
}

/// cond arm read/write (symmetric: read arm slices / write back the whole cond payload;
/// hints kept). Returns an offset handle: the arm stays readable across later appends.
fn condArmOf(sema: *const Sema, owner: Air.Inst.Index, arm: Arm) BodyRef {
    const payload = dataOf(sema, owner).pl_op.payload;
    const view = airViewOf(sema);
    const cond_extra = view.extraData(Air.CondBr, payload);
    const then_len: usize = cond_extra.data.then_body_len;
    const else_len: usize = cond_extra.data.else_body_len;
    if (arm == .then_body) return borrowBody(sema, cond_extra.end, @intCast(then_len));
    return borrowBody(sema, cond_extra.end + then_len, @intCast(else_len));
}

/// Re-fetch the owner body (called after synthesis; the offset handle stays valid across
/// the appends synthesis performs). The main body has no container: convert its live slice
/// at the borrow point (no append happens inside this call, so the conversion is exact).
fn ownerBodyOf(sema: *const Sema, marker_loc: MarkerLoc) BodyRef {
    if (marker_loc.arm != .body) return condArmOf(sema, marker_loc.owner.?, marker_loc.arm);
    if (marker_loc.owner == null) return bodyRefOf(sema, airViewOf(sema).getMainBody());
    const payload = dataOf(sema, marker_loc.owner.?).ty_pl.payload;
    const view = airViewOf(sema);
    const block_extra = view.extraData(Air.Block, payload);
    return borrowBody(sema, block_extra.end, block_extra.data.body_len);
}

/// Write back the owner body (new payload re-pointed, old body orphaned; cond arms
/// rebuild the whole payload, body order then->else unchanged).
fn writeBodyAt(sema: *Sema, location: MarkerLoc, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var writer = LowerWriter{ .sema = sema };
    if (location.arm == .body) {
        if (location.owner == null) {
            try writer.setMainBody(replacement);
            return;
        }
        const new_block_extra = try sema.addExtra(Air.Block{ .body_len = @intCast(replacement.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, replacement.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(replacement));
        setPayload(sema, location.owner.?, new_block_extra);
        return;
    }
    const owner = location.owner.?;
    const extra_idx = dataOf(sema, owner).pl_op.payload;
    const view = airViewOf(sema);
    const cond_extra = view.extraData(Air.CondBr, extra_idx);
    // Reserve the header plus both arms before borrowing anything from air_extra. A slice
    // taken before this reservation would dangle once the array grows, and reading it back
    // would splice freed memory into the body (debug fills freed memory with 0xAA, an
    // instruction index that names nothing). The lengths are values, so sizing the
    // reservation needs no borrow, and every append after it is AssumeCapacity.
    const hints = cond_extra.data.branch_hints;
    const old_then_len: usize = cond_extra.data.then_body_len;
    const old_else_len: usize = cond_extra.data.else_body_len;
    const in_then = location.arm == .then_body;
    const new_then_len: usize = if (in_then) replacement.len else old_then_len;
    const new_else_len: usize = if (in_then) old_else_len else replacement.len;
    try sema.air_extra.ensureUnusedCapacity(
        gpa,
        @typeInfo(Air.CondBr).@"struct".fields.len + new_then_len + new_else_len,
    );
    const other_arm: BodyRef = if (in_then)
        borrowBody(sema, cond_extra.end + old_then_len, @intCast(old_else_len))
    else
        borrowBody(sema, cond_extra.end, @intCast(old_then_len));
    // Derived after the last growth below none follows: every append from here is
    // AssumeCapacity against the reservation above, which cannot move the store, so these
    // immediates stay exact (see BodyRef R4).
    const then_arm: []const Air.Inst.Index = if (in_then) replacement else other_arm.get();
    const else_arm: []const Air.Inst.Index = if (in_then) other_arm.get() else replacement;
    const new_cond_extra = sema.addExtraAssumeCapacity(Air.CondBr{
        .then_body_len = @intCast(then_arm.len),
        .else_body_len = @intCast(else_arm.len),
        .branch_hints = hints,
    });
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm));
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_arm));
    setPayload(sema, owner, new_cond_extra);
}

/// Splice the owner body (insert items at pos; via readBody/writeBody, main/block/cond
/// arms unified).
fn spliceAtLoc(sema: *Sema, location: MarkerLoc, items: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var rebuilt_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer rebuilt_body.deinit(gpa);
    var owner_scan = ownerBodyOf(sema, location).cursor();
    while (owner_scan.next()) |member| {
        const k = owner_scan.pos - 1;
        try rebuilt_body.append(gpa, member);
        if (k == location.pos) try rebuilt_body.appendSlice(gpa, items);
    }
    try writeBodyAt(sema, location, rebuilt_body.items);
}

/// Clean up marker residue (unused void -> dbg no-op).
fn clobberMarker(sema: *Sema, marker: Air.Inst.Index) void {
    const live_tags = sema.air_instructions.items(.tag);
    const live_datas = sema.air_instructions.items(.data);
    live_tags[@intFromEnum(marker)] = .dbg_empty_stmt;
    live_datas[@intFromEnum(marker)] = .{ .no_op = {} };
}

/// Expand a single z_resume. true on success; false on shape mismatch (caller skips,
/// leftover markers preserve the baseline).
fn expandResumeOne(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index) Zcu.SemaError!bool {
    const gpa = pt.zcu.gpa;
    var decode: DriveDecode = undefined;
    if (!try decodeDriveChain(pt, sema, marker, &decode)) {
        log.debug("resume decode-fail marker=%{}", .{@intFromEnum(marker)});
        return false;
    }
    var synthesized = (try driveActorInner(pt, sema, &decode)) orelse {
        log.debug("resume inner-fail marker=%{} t=%{}", .{ @intFromEnum(marker), @intFromEnum(decode.task_ref) });
        return false;
    };
    defer synthesized.deinit(gpa);
    try spliceAtLoc(sema, decode.marker_loc, synthesized.items);
    clobberMarker(sema, marker);
    return true;
}

/// Expand a single z_cancel (spec section 5.5: canceling set-bit + thin resume wrapper;
/// already-set skips driving). true on success; false on shape mismatch (caller skips,
/// leftover markers preserve the baseline). Outer native if (is_cancel? skip : set-bit +
/// drive); drive all inside the else arm, the main splice takes only [cancel_ptr, is_c,
/// outer] (single home, yield-value discipline). .canceled finale translation left to the
/// compositor/root boundary (actors return only yielded/done).
fn expandCancelOne(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index) Zcu.SemaError!bool {
    const gpa = pt.zcu.gpa;
    var decode: DriveDecode = undefined;
    if (!try decodeDriveChain(pt, sema, marker, &decode)) return false;
    // canceling bit (Task field 1: bool; meta0/state2, same order as ztask.zig).
    const bool_ty = Type.fromInterned(.bool_type);
    var writer = LowerWriter{ .sema = sema };
    const cancel_ptr_idx = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        decode.task_ref,
        z_task_field_canceling,
    );
    const is_canceling_idx = try writer.appendLoad(Air.internedToRef(bool_ty.toIntern()), cancel_ptr_idx.toRef());
    const store_true_idx = try writer.appendStore(cancel_ptr_idx.toRef(), .bool_true);
    var synthesized = (try driveActorInner(pt, sema, &decode)) orelse return false;
    defer synthesized.deinit(gpa);
    const outer_block_idx = try writer.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    const then_br_idx = try writer.appendBr(outer_block_idx, .void_value);
    const else_br_idx = try writer.appendBr(outer_block_idx, .void_value);
    var else_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer else_arm.deinit(gpa);
    try else_arm.append(gpa, store_true_idx);
    try else_arm.appendSlice(gpa, synthesized.items);
    try else_arm.append(gpa, else_br_idx);
    const outer_cond_idx = try writer.appendCondBr(is_canceling_idx.toRef(), &.{then_br_idx}, else_arm.items);
    {
        const outer_block_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{outer_cond_idx}));
        setPayload(sema, outer_block_idx, outer_block_pay);
    }
    var cancel_prefix: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer cancel_prefix.deinit(gpa);
    try cancel_prefix.appendSlice(gpa, &.{ cancel_ptr_idx, is_canceling_idx, outer_block_idx });
    try spliceAtLoc(sema, decode.marker_loc, cancel_prefix.items);
    clobberMarker(sema, marker);
    return true;
}

/// Expand top-level z_spawns one by one in plain fns (alloc adjudication + head init +
/// first call + state branch). Per-marker independent; any ill-fitting step skips that
/// marker (residue -> codegen TODO, baseline behavior).
fn expandSpawn(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!void {
    _ = func_index;
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var skipped: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer skipped.deinit(gpa);
    while (true) {
        // Block-nested locating (recursive DFS; first unskipped z_spawn wins).
        const target = findUnskipped(sema, .spawn, &skipped);
        const marker = target orelse return;
        if (!try expandSpawnOne(pt, sema, marker)) {
            try skipped.put(gpa, marker, {});
        }
    }
}

/// Expand a single z_spawn. true on success; false on shape mismatch (caller skips,
/// leftover markers preserve the baseline). Convention: decode time (reads) strictly
/// separated from synthesis time (appends) - appends may reallocate arrays,
/// invalidating items slices held by decode; synthesis-time reads always re-fetch,
/// writes always by index.
fn expandSpawnOne(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    // -- decode time (read-only, no appends; reads stay live per use so later synthesis
    // appends cannot dangle them - R5) --
    // marker: Eu = !*@Task(); ZSpawn{allocator, zcall, alloc}.
    const view = airViewOf(sema);
    const marker_ty = dataOf(sema, marker).ty_pl.ty.toType();
    if (marker_ty.zigTypeTag(zcu) != .error_union) return false;
    const spawn_error_union = marker_ty;
    const task_ty = spawn_error_union.errorUnionPayload(zcu).childType(zcu);
    const marker_payload = dataOf(sema, marker).ty_pl.payload;
    const zcall_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[marker_payload + 1]);
    const alloc_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[marker_payload + 2]);
    // zcall: R + inner .call ref (trailing).
    const zcall_idx = zcall_ref.toIndexAllowNone() orelse return false;
    if (tagOf(sema, zcall_idx) != .@"z_call") return false;
    const zcall_ty_pl = dataOf(sema, zcall_idx).ty_pl;
    const result_ty = zcall_ty_pl.ty.toType();
    const inner_idx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[zcall_ty_pl.payload + 1]);
    // inner .call: callee + user args (trailing 3 hidden slots backfilled later).
    if (tagOf(sema, inner_idx) != .call) return false;
    const inner_call_op = dataOf(sema, inner_idx).pl_op;
    const inner_call_payload = inner_call_op.payload;
    const arg_count: usize = @intCast(sema.air_extra.items[inner_call_payload]);
    if (arg_count < z_hidden_param_count) return false;
    const inner_call_args: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[inner_call_payload + 1 ..][0..arg_count]);
    // Call extra holds no callee (callee lives in pl_op.operand): [user args.., hidden
    // x3]. Copy user args into an owned array: synthesis-time addExtra may reallocate
    // extra, dangling borrowed slices (the v6 case: splice reading freed memory writes
    // garbage bodies). Refs are value types; copying guards against reallocation.
    const user_args = inner_call_args[0 .. arg_count - z_hidden_param_count];
    var user_args_owned: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
    defer user_args_owned.deinit(gpa);
    try user_args_owned.appendSlice(gpa, user_args);
    const callee_value = (sema.resolveValue(inner_call_op.operand) catch return false) orelse return false;
    // Look up frame in the table (key order: func instance -> owner_nav template, same as
    // z_fn_user_ret_types). On miss synchronously analyze callee through the normal path
    // (queue async, the caller hook always runs first; generic nesting sets precedent).
    // Must use ensureFuncBodyUpToDate, never analyzeFnBodyInner: the latter only sets
    // Sema's is_analyzed flag yet skips analyzeFuncBody's trailing
    // queueJob(.codegen_func), so callee never enters codegen (declare internal with no
    // definition, libLLVM parse abort; the spawn0 case). ensure runs the full pipeline
    // (leaf hook registers frame + queues codegen), returning idempotently when already
    // analyzed. cycle-guard: recursive z_call re-entry means skip (infinite frames
    // illegal anyway, the outer layer rejects harder).
    const frame_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const interned_index = callee_value.toIntern();
        if (zcu.frame_ty_of.get(interned_index)) |owner_frame_ty| break :blk Type.fromInterned(owner_frame_ty);
        const owner_nav = ip.indexToKey(interned_index).func.owner_nav;
        if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(owner_nav)))) |owner_frame_ty|
            break :blk Type.fromInterned(owner_frame_ty);
        if (zcu.z_expand_active.contains(interned_index)) return false;
        zcu.z_expand_active.put(gpa, interned_index, {}) catch return false;
        zcu.comp.mutex.unlock();
        defer zcu.comp.mutex.lock();
        pt.ensureFuncBodyUpToDate(interned_index) catch return false;
        _ = zcu.z_expand_active.swapRemove(interned_index);
        if (zcu.frame_ty_of.get(interned_index)) |owner_frame_ty| break :blk Type.fromInterned(owner_frame_ty);
        if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(owner_nav)))) |owner_frame_ty|
            break :blk Type.fromInterned(owner_frame_ty);
        return false;
    };
    // Measure Task + state union (resolveFields failure propagates; a broken task head =
    // a systemic error reported loudly).
    try task_ty.resolveFields(pt);
    const task_size = task_ty.abiSizeSema(pt) catch return false;
    const frame_size = frame_ty.abiSizeSema(pt) catch return false;
    const task_struct = zcu.typeToStruct(task_ty) orelse return false;
    if (task_struct.field_types.len <= 2) return false;
    const state_union_ty = Type.fromInterned(task_struct.field_types.get(ip)[2]);
    if (state_union_ty.zigTypeTag(zcu) != .@"union") return false;
    const tag_ty = state_union_ty.unionTagType(zcu) orelse return false;
    // User arg types (fetched all at once before synthesis-time appends).
    var arg_tys: std.ArrayListUnmanaged(Type) = .empty;
    defer arg_tys.deinit(gpa);
    for (user_args_owned.items) |user_arg| try arg_tys.append(gpa, view.typeOf(user_arg, ip));
    // alloc shape: Sema Plan-B join (unwrap_errunion_payload of a helper .call with
    // exactly 2 args; success value is []u8). The OOM error road lives in Sema's err
    // arm; the pass consumes only the success value.
    const alloc_idx = alloc_ref.toIndexAllowNone() orelse return false;
    if (tagOf(sema, alloc_idx) != .unwrap_errunion_payload) return false;
    const alloc_call_ref = dataOf(sema, alloc_idx).ty_op.operand;
    const alloc_call_idx = alloc_call_ref.toIndexAllowNone() orelse return false;
    if (tagOf(sema, alloc_call_idx) != .call) return false;
    const alloc_call_payload = dataOf(sema, alloc_call_idx).pl_op.payload;
    if (sema.air_extra.items[alloc_call_payload] != 2) return false;
    // try success values must not be error unions (helper signature fixed at EU![]u8,
    // success values always []u8).
    if (view.typeOf(alloc_ref, ip).zigTypeTag(zcu) == .error_union) return false;
    // Locate (all must hit in the same body with alloc < inner < zcall < marker;
    // block-nested owners consistent).
    const alloc_loc = locateMarkerBody(sema, alloc_idx) orelse return false;
    const inner_loc = locateMarkerBody(sema, inner_idx) orelse return false;
    const zcall_loc = locateMarkerBody(sema, zcall_idx) orelse return false;
    const marker_loc = locateMarkerBody(sema, marker) orelse return false;
    if (alloc_loc.owner != inner_loc.owner or inner_loc.owner != zcall_loc.owner or zcall_loc.owner != marker_loc.owner) return false;
    if (alloc_loc.arm != inner_loc.arm or inner_loc.arm != zcall_loc.arm or zcall_loc.arm != marker_loc.arm) return false;
    const marker_body_loc = marker_loc;
    const alloc_pos = alloc_loc.pos;
    const param_pos = inner_loc.pos;
    const zcall_pos = zcall_loc.pos;
    const marker_pos = marker_loc.pos;
    if (!(alloc_pos < param_pos and param_pos < zcall_pos and zcall_pos < marker_pos)) return false;
    // Splice point for the task prologue. The prologue reads the alloc and every user arg, so
    // it must follow the last of them. Sema emits an argument where its expression sits, and a
    // slice argument materializes (array_to_slice) only just before the call, hence after the
    // alloc: anchoring at the alloc alone puts those stores ahead of the instructions they
    // read, which breaks dominance and leaves air.value returning null for them. Arguments
    // defined in an enclosing body already dominate the prologue, so only same-body ones
    // constrain the position (an operand of the inner call is by construction defined in the
    // same body or an enclosing one).
    var task_init_pos = alloc_pos;
    for (user_args_owned.items) |user_arg| {
        const user_arg_idx = user_arg.toIndexAllowNone() orelse continue; // comptime ref: no position
        const user_arg_loc = locateMarkerBody(sema, user_arg_idx) orelse return false;
        const same_body = user_arg_loc.owner == marker_body_loc.owner and
            user_arg_loc.arm == marker_body_loc.arm;
        if (!same_body) continue;
        if (user_arg_loc.pos > task_init_pos) task_init_pos = user_arg_loc.pos;
    }
    if (task_init_pos >= param_pos) return false; // the prologue must stay ahead of the call

    // -- synthesis time (appends; re-fetch reads, index writes) --
    const usize_ty = Type.fromInterned(.usize_type);
    const u32_ty = Type.fromInterned(.u32_type);
    const u8_ty = Type.fromInterned(.u8_type);
    const bool_ty = Type.fromInterned(.bool_type);
    const void_ty = Type.fromInterned(.void_type);
    const void_ref = Air.internedToRef(void_ty.toIntern());
    const spawn_eu_ref = Air.internedToRef(spawn_error_union.toIntern());
    const task_ptr_ref = Air.internedToRef(spawn_error_union.errorUnionPayload(zcu).toIntern());
    const u8_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u8_ty)).toIntern());
    // Byte-arithmetic carriers must be [*]u8 (.many): ptr_add on *u8 (.one) emits a
    // dual-index GEP as if "pointing at an array" (illegal); on .many it emits a single
    // index. slice_elem_ptr results are still *u8 (upstream shape).
    const bytes_ptr_ref = Air.internedToRef((try pt.ptrType(.{
        .child = .u8_type, .flags = .{ .size = .many },
    })).toIntern());
    const u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());
    const bool_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern());
    const state_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(state_union_ty)).toIntern());
    const result_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(result_ty)).toIntern());
    const frame_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(frame_ty)).toIntern());
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    // void-R result slot's typed null: untyped .null_value must not enter call args
    // directly (LLVM lowerValue .null explodes; the normal road has Sema coerce to typed
    // null at call sites).
    const opt_anyopaque_null_ref = Air.internedToRef((try pt.nullValue(
        try pt.optionalType(anyopaque_ptr_ty.toIntern()),
    )).toIntern());
    const total_ref = Air.internedToRef((try pt.intValue(usize_ty, task_size + frame_size)).toIntern());
    // Frame start offset = sizeT (after the task head; the sizeT+sizeF total only sizes
    // the allocation).
    const frame_off_ref = Air.internedToRef((try pt.intValue(usize_ty, task_size)).toIntern());
    const zero_u32 = Air.internedToRef((try pt.intValue(u32_ty, 0)).toIntern());
    const running_tag = try actorFieldRef(pt, tag_ty, z_state_running);
    const yielded_tag = try actorFieldRef(pt, tag_ty, z_state_yielded);
    const done_tag = try actorFieldRef(pt, tag_ty, z_state_done);
    const actor_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return false;
        break :blk Type.fromInterned(zcu.z_actor_ret_ty);
    };
    const actor_yielded_ref = try actorFieldRef(pt, actor_ty, z_actor_yielded);

    var writer = LowerWriter{ .sema = sema };
    var task_init_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer task_init_insts.deinit(gpa);
    var state_branch_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer state_branch_insts.deinit(gpa);
    // EXP-A: slice-head init + frame placement + params + result slot (alloc is the
    // Sema Plan-B join ok-arm unwrap []u8, no unpacking; the OOM error road stays in
    // Sema's err arm).
    const base_idx = try writer.appendInstIndex(.{ .tag = .slice_elem_ptr, .data = .{ .ty_pl = .{
        .ty = u8_ptr_ref,
        .payload = try sema.addExtra(Air.Bin{ .lhs = alloc_ref, .rhs = .zero_usize }),
    } } });
    try task_init_insts.append(gpa, base_idx);
    const task_idx = try writer.appendBitcast(task_ptr_ref, base_idx.toRef());
    try task_init_insts.append(gpa, task_idx);
    const cancel_ptr_idx = try writer.appendFieldPtr(bool_ptr_ref, task_idx.toRef(), z_task_field_canceling);
    const cancel_st_idx = try writer.appendStore(cancel_ptr_idx.toRef(), .bool_false);
    try task_init_insts.appendSlice(gpa, &.{ cancel_ptr_idx, cancel_st_idx });
    const state_ptr_idx = try writer.appendFieldPtr(state_ptr_ref, task_idx.toRef(), z_task_field_state);
    const running_state_idx = try writer.appendSetUnionTag(state_ptr_idx.toRef(), running_tag);
    try task_init_insts.appendSlice(gpa, &.{ state_ptr_idx, running_state_idx });
    // Drive entry: erase the actor address into the task head. The drive synthesis
    // (`@resume`/`@cancel`) loads it and calls through it, so a driver needs no spawn
    // chain in scope (a task's data pointer does not name its actor, and the same
    // `@Task()` type is shared by every actor of the same signature). Type + field offset
    // come from the task type itself, so the layout stays defined in one place.
    const entry_ty = task_ty.fieldType(@as(usize, z_task_field_entry), zcu);
    const entry_ptr_idx = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(entry_ty)).toIntern()),
        task_idx.toRef(),
        z_task_field_entry,
    );
    const entry_val_idx = try writer.appendBitcast(
        Air.internedToRef(entry_ty.toIntern()),
        dataOf(sema, inner_idx).pl_op.operand,
    );
    const entry_store_idx = try writer.appendStore(entry_ptr_idx.toRef(), entry_val_idx.toRef());
    try task_init_insts.appendSlice(gpa, &.{ entry_ptr_idx, entry_val_idx, entry_store_idx });
    // meta defaults: allocator memory uninitialized means default, skip the store.
    const task_bytes_idx = try writer.appendBitcast(bytes_ptr_ref, task_idx.toRef());
    try task_init_insts.append(gpa, task_bytes_idx);
    const frame_bytes_idx = try writer.appendInstIndex(.{ .tag = .ptr_add, .data = .{ .ty_pl = .{
        .ty = bytes_ptr_ref,
        .payload = try sema.addExtra(Air.Bin{ .lhs = task_bytes_idx.toRef(), .rhs = frame_off_ref }),
    } } });
    try task_init_insts.append(gpa, frame_bytes_idx);
    const frame_ptr_idx = try writer.appendBitcast(anyopaque_ptr_ref, frame_bytes_idx.toRef());
    try task_init_insts.append(gpa, frame_ptr_idx);
    const frame_typed_idx = try writer.appendBitcast(frame_ptr_ref, frame_ptr_idx.toRef());
    try task_init_insts.append(gpa, frame_typed_idx);
    const pc_ptr_idx = try writer.appendFieldPtr(u32_ptr_ref, frame_typed_idx.toRef(), z_frame_field_pc);
    const pc_store_idx = try writer.appendStore(pc_ptr_idx.toRef(), zero_u32);
    try task_init_insts.appendSlice(gpa, &.{ pc_ptr_idx, pc_store_idx });
    for (user_args_owned.items, 0..) |user_arg, cursor| {
        const arg_ty = arg_tys.items[cursor];
        const fp_idx = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(arg_ty)).toIntern()),
            frame_typed_idx.toRef(),
            @intCast(1 + cursor),
        );
        const arg_store_idx = try writer.appendStore(fp_idx.toRef(), user_arg);
        try task_init_insts.appendSlice(gpa, &.{ fp_idx, arg_store_idx });
    }
    // result slot: void R passes typed null (callee ignores); non-void takes the
    // state.done payload. Arg types must match callee params (?*anyopaque): *R -> bitcast
    // *anyopaque -> wrap_optional.
    const result_ref: Air.Inst.Ref = if (result_ty.toIntern() == .void_type) opt_anyopaque_null_ref else blk: {
        const result_ptr_idx = try writer.appendInstIndex(.{
            .tag = .struct_field_ptr_index_3, .data = .{ .ty_op = .{
            .ty = result_ptr_ref, .operand = state_ptr_idx.toRef(),
        } } });
        try task_init_insts.append(gpa, result_ptr_idx);
        const result_any_ptr = try writer.appendBitcast(anyopaque_ptr_ref, result_ptr_idx.toRef());
        try task_init_insts.append(gpa, result_any_ptr);
        const wrapped_optional = try writer.appendWrapOptional(
            Air.internedToRef((try pt.optionalType(anyopaque_ptr_ty.toIntern())).toIntern()),
            result_any_ptr.toRef(),
        );
        try task_init_insts.append(gpa, wrapped_optional);
        break :blk wrapped_optional.toRef();
    };
    // Backfill hidden slots (write by index; extra reallocation never affects indices).
    {
        const extra_items = sema.air_extra.items;
        extra_items[alloc_call_payload + 2] = @intFromEnum(total_ref);
    }
    {
        const live_datas = sema.air_instructions.items(.data);
        const extra_items = sema.air_extra.items;
        const backfill_payload = live_datas[@intFromEnum(inner_idx)].pl_op.payload;
        const arg_ref_count: usize = @intCast(extra_items[backfill_payload]);
        extra_items[backfill_payload + arg_ref_count - 2] = @intFromEnum(task_idx.toRef());
        extra_items[backfill_payload + arg_ref_count - 1] = @intFromEnum(frame_ptr_idx.toRef());
        extra_items[backfill_payload + arg_ref_count] = @intFromEnum(result_ref);
    }
    // EXP-B: first-call state branch (inserted after inner; ar value read in place). Sema
    // native-if isomorphic: outer block + dual-arm br. Arms always end with br
    // (structural requirement: block arms must converge with a terminator, br carrying
    // the block result; the spawn0 case is the counterexample).
    const actor_result_ref: Air.Inst.Ref = inner_idx.toRef();
    const is_yielded_idx = try writer.appendCmpEq(actor_result_ref, actor_yielded_ref);
    try state_branch_insts.append(gpa, is_yielded_idx);
    const outer_block_idx = try writer.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = void_ref, .payload = 0,
    } } });
    try state_branch_insts.append(gpa, outer_block_idx);
    const yielded_state_idx = try writer.appendSetUnionTag(state_ptr_idx.toRef(), yielded_tag);
    const yield_br_idx = try writer.appendBr(outer_block_idx, .void_value);
    const done_state_idx = try writer.appendSetUnionTag(state_ptr_idx.toRef(), done_tag);
    const done_br_idx = try writer.appendBr(outer_block_idx, .void_value);
    const outer_cond_idx = try writer.appendCondBr(
        is_yielded_idx.toRef(), &.{ yielded_state_idx, yield_br_idx }, &.{ done_state_idx, done_br_idx },
    );
    // cond2 lives only inside the ob2 body (extra exclusive; entering the main body means
    // walked twice, see section 6.8).
    {
        const outer_block_extra = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{outer_cond_idx}));
        setPayload(sema, outer_block_idx, outer_block_extra);
    }
    // splice + marker eliminated in place (unused zcall -> dbg no-op; zspawn -> wrap payload
    // which is the task value). cur_body must be re-fetched: synthesis-time addExtra may
    // reallocate extra, dangling decode-time borrowed slices (the v6 case: reading freed
    // memory writes garbage bodies). task_init_pos/param_pos are position values, immune to reallocation.
    // Block nesting: dual-point insertion inside the home body (main/block bodies/cond
    // arms uniformly through writeBodyAt).
    var new_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_body.deinit(gpa);
    var owner_scan = ownerBodyOf(sema, marker_body_loc).cursor();
    while (owner_scan.next()) |inst| {
        const k = owner_scan.pos - 1;
        try new_body.append(gpa, inst);
        if (k == task_init_pos) try new_body.appendSlice(gpa, task_init_insts.items);
        if (k == param_pos) try new_body.appendSlice(gpa, state_branch_insts.items);
    }
    try writeBodyAt(sema, marker_body_loc, new_body.items);
    {
        const live_tags = sema.air_instructions.items(.tag);
        const live_datas = sema.air_instructions.items(.data);
        live_tags[@intFromEnum(zcall_idx)] = .dbg_empty_stmt;
        live_datas[@intFromEnum(zcall_idx)] = .{ .no_op = {} };
        live_tags[@intFromEnum(marker)] = .wrap_errunion_payload;
        live_datas[@intFromEnum(marker)] = .{ .ty_op = .{ .ty = spawn_eu_ref, .operand = task_idx.toRef() } };
    }
    return true;
}

// ==== Part 18: LowerWriter + emission helpers ====
/// AIR append writer (hook points have no Block context; operate on sema arrays
/// directly).
const LowerWriter = struct {
    sema: *Sema,

    fn append(writer: *LowerWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Ref {
        return (try writer.appendInstIndex(inst)).toRef();
    }

    fn appendInstIndex(writer: *LowerWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Index {
        const sema = writer.sema;
        try sema.air_instructions.ensureUnusedCapacity(sema.gpa, 1);
        const idx: Air.Inst.Index = @enumFromInt(sema.air_instructions.len);
        sema.air_instructions.appendAssumeCapacity(inst);
        return idx;
    }

    fn lastRef(writer: *LowerWriter) Zcu.SemaError!Air.Inst.Ref {
        const sema = writer.sema;
        if (sema.air_instructions.len == 0) return error.OutOfMemory;
        return @as(Air.Inst.Index, @enumFromInt(sema.air_instructions.len - 1)).toRef();
    }

    fn appendFieldPtr(
        writer: *LowerWriter,
        ty: Air.Inst.Ref,
        base: Air.Inst.Ref,
        field: u32,
    ) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = ty,
            .payload = try appendFieldPayload(writer.sema, base, field),
        } } });
    }

    fn appendStore(writer: *LowerWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = lhs, .rhs = rhs,
        } } });
    }

    fn appendBitcast(writer: *LowerWriter, ty: Air.Inst.Ref, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = ty, .operand = operand,
        } } });
    }

    fn appendLoad(writer: *LowerWriter, ty: Air.Inst.Ref, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
            .ty = ty, .operand = operand,
        } } });
    }

    fn appendRet(writer: *LowerWriter, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = operand } });
    }

    fn appendBr(writer: *LowerWriter, block: Air.Inst.Index, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
            .block_inst = block, .operand = operand,
        } } });
    }

    fn appendCmpEq(writer: *LowerWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
            .lhs = lhs, .rhs = rhs,
        } } });
    }

    fn appendCmpGte(writer: *LowerWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .cmp_gte, .data = .{ .bin_op = .{
            .lhs = lhs, .rhs = rhs,
        } } });
    }

    fn appendCmpLte(writer: *LowerWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .cmp_lte, .data = .{ .bin_op = .{
            .lhs = lhs, .rhs = rhs,
        } } });
    }

    fn appendBoolAnd(writer: *LowerWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .bool_and, .data = .{ .bin_op = .{
            .lhs = lhs, .rhs = rhs,
        } } });
    }

    fn appendSub(writer: *LowerWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
            .lhs = lhs, .rhs = rhs,
        } } });
    }

    fn appendAdd(writer: *LowerWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .add, .data = .{ .bin_op = .{
            .lhs = lhs, .rhs = rhs,
        } } });
    }

    fn appendSetUnionTag(
        writer: *LowerWriter,
        lhs: Air.Inst.Ref,
        rhs: Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
            .lhs = lhs, .rhs = rhs,
        } } });
    }

    fn appendTrunc(writer: *LowerWriter, ty: Air.Inst.Ref, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
            .ty = ty, .operand = operand,
        } } });
    }

    fn appendWrapOptional(
        writer: *LowerWriter,
        ty: Air.Inst.Ref,
        operand: Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
            .ty = ty, .operand = operand,
        } } });
    }

    fn appendIntcast(writer: *LowerWriter, ty: Air.Inst.Ref, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .intcast, .data = .{ .ty_op = .{
            .ty = ty, .operand = operand,
        } } });
    }

    fn appendOptionalPayload(
        writer: *LowerWriter,
        ty: Air.Inst.Ref,
        operand: Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInstIndex(.{ .tag = .optional_payload, .data = .{ .ty_op = .{
            .ty = ty, .operand = operand,
        } } });
    }

    // z-pass plant-label: z_label pure labeling (void result; id carried by the ZLabel
    // payload).
    fn appendZLabel(writer: *LowerWriter, id: u32) Zcu.SemaError!Air.Inst.Index {
        const payload = try writer.sema.addExtra(Air.ZLabel{ .id = id });
        return writer.appendInstIndex(.{ .tag = .z_label, .data = .{ .ty_pl = .{
            .ty = .void_type, .payload = payload,
        } } });
    }

    fn appendZLabelAddr(
        writer: *LowerWriter,
        id: u32,
        usize_ref: Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        const payload = try writer.sema.addExtra(Air.ZLabelAddr{ .id = id });
        return writer.appendInstIndex(.{ .tag = .z_labeladdr, .data = .{ .ty_pl = .{
            .ty = usize_ref, .payload = payload,
        } } });
    }

    // z-pass: synthesize z_br (static direct jump; void result; id carried by the ZBr
    // payload).
    fn appendZBr(writer: *LowerWriter, id: u32) Zcu.SemaError!Air.Inst.Index {
        const payload = try writer.sema.addExtra(Air.ZBr{ .id = id });
        return writer.appendInstIndex(.{ .tag = .z_br, .data = .{ .ty_pl = .{
            .ty = .void_type, .payload = payload,
        } } });
    }

    // z-pass: synthesize z_condbr (static conditional direct jump; operand = cond;
    // targets carried by the ZCondBr payload).
    fn appendZCondBr(
        writer: *LowerWriter,
        cond: Air.Inst.Ref,
        then_id: u32,
        else_id: u32,
    ) Zcu.SemaError!Air.Inst.Index {
        const payload = try writer.sema.addExtra(Air.ZCondBr{ .t_id = then_id, .f_id = else_id });
        return writer.appendInstIndex(.{ .tag = .z_condbr, .data = .{ .pl_op = .{
            .operand = cond, .payload = payload,
        } } });
    }

    // z-pass: only entry dynamic dispatch uses this (target = base+pc computed at
    // runtime; target table = all dynamic pcs). Iron rule: every statically-known target
    // takes z_br / z_condbr; passing singleton dispatch_ids here is banned.
    fn appendZIndirectBr(
        writer: *LowerWriter,
        target: Air.Inst.Ref,
        dispatch_ids: []const u32,
    ) Zcu.SemaError!Air.Inst.Index {
        const sema = writer.sema;
        const payload = try sema.addExtra(Air.ZIndirectBr{ .ids_len = @intCast(dispatch_ids.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, dispatch_ids.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(dispatch_ids));
        return writer.appendInstIndex(.{ .tag = .z_indirectbr, .data = .{ .pl_op = .{
            .operand = target, .payload = payload,
        } } });
    }

    /// Synthesize cond_br (branch bodies need exclusive extra; re-entry arms always end
    /// with br to converge, a structural requirement).
    fn appendCondBr(
        writer: *LowerWriter,
        cond: Air.Inst.Ref,
        then_body: []const Air.Inst.Index,
        else_body: []const Air.Inst.Index,
    ) Zcu.SemaError!Air.Inst.Index {
        const sema = writer.sema;
        const payload = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(then_body.len),
            .else_body_len = @intCast(else_body.len),
            .branch_hints = .{},
        });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, then_body.len + else_body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_body));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_body));
        return writer.appendInstIndex(.{ .tag = .cond_br, .data = .{ .pl_op = .{
            .operand = cond, .payload = payload,
        } } });
    }

    fn appendBlock(
        writer: *LowerWriter,
        body: []const Air.Inst.Index,
        ty: Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        const sema = writer.sema;
        const payload = try sema.addExtra(Air.Block{ .body_len = @intCast(body.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(body));
        return writer.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
            .ty = ty, .payload = payload,
        } } });
    }

    fn setMainBody(writer: *LowerWriter, body: []const Air.Inst.Index) Zcu.SemaError!void {
        const sema = writer.sema;
        const payload = try sema.addExtra(Air.Block{ .body_len = @intCast(body.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(body));
        sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)] = payload;
    }
};

// ==== Part 19 (spike): flat CFG plan over CfgSurvey ====
// Throwaway branch work for the two-phase emitter (see
// docs/discussions/2026-09-14-flat-cfg-spike.md). Building a plan appends nothing to the AIR,
// so it can never change behavior; the compile-time gate keeps this whole part out of the
// analyzed program on the mainline.
const enable_flat_cfg_spike = true;

/// The two halves the flat path puts in a try's place: a flag that says whether the operand
/// holds an error, and the payload read the value consumers follow. The try instruction itself
/// stays untouched so the survey can still find the error path it owns.
const FlatTryLowered = struct {
    flag: Air.Inst.Index,
    payload: Air.Inst.Index,
};

/// Label assignment over the flat body survey. A plan is pure data: one entry label per body
/// (body 0 sits at the pc base, label 0), one join label per container (the position right
/// after the container in its parent body), and one continuation label per suspend site. The
/// continuation labels are the dispatch targets the pc already addresses, so they never move
/// once issued; body and join labels are internal static branch targets.
const FlatPlan = struct {
    body_label: std.ArrayListUnmanaged(u32) = .empty,
    cont_label: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Suspend sites (z_yield and z_call) in emission order: body id order, then body position.
    sites: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Join label of every container instruction. A `br` targeting the container lands here
    /// (break), and a then/else or case body falls through here.
    after_label: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Body id of a `loop`'s body, the target a `repeat` jumps back to (continue).
    loop_body_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// The stand-ins a lowered try was given, keyed by the try instruction.
    try_lowered: std.AutoHashMapUnmanaged(Air.Inst.Index, FlatTryLowered) = .empty,
    /// One past the highest label issued; labels are dense over [0, label_count).
    label_count: u32 = 1,

    fn deinit(self: *FlatPlan, gpa: std.mem.Allocator) void {
        self.body_label.deinit(gpa);
        self.cont_label.deinit(gpa);
        self.sites.deinit(gpa);
        self.after_label.deinit(gpa);
        self.loop_body_of.deinit(gpa);
        self.try_lowered.deinit(gpa);
    }
};

/// True for the tags that own a child body and a join position. Mirrors CfgSurvey's walk
/// registration, so a container the survey tabled always gets a join label.
fn flatCfgContainerTag(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .block, .loop, .cond_br, .@"try", .try_cold, .try_ptr, .try_ptr_cold,
        .switch_br, .loop_switch_br, .dbg_inline_block => true,
        else => false,
    };
}

/// True for the instructions the flat emitter lays down in place, i.e. keeps in a register.
/// Framed storage (alloc/ret_ptr), no-code decorations, containers and markers shape the body
/// instead, and a terminator has no consumer. The cross-suspend analysis weighs only these.
fn flatCfgRegisterValue(tag: Air.Inst.Tag) bool {
    if (flatCfgContainerTag(tag)) return false;
    return switch (tag) {
        .arg, .alloc, .ret_ptr, .inferred_alloc, .inferred_alloc_comptime,
        .dbg_stmt, .dbg_empty_stmt, .dbg_var_val, .dbg_var_ptr, .dbg_arg_inline,
        .br, .ret, .ret_safe, .ret_load, .repeat, .unreach, .trap,
        .z_yield, .@"z_call", .z_spawn, .z_resume, .z_cancel, .z_task, .z_task_ty,
        => false,
        else => true,
    };
}

/// Cross-suspend spill plan: which register values ride a frame slot. The criterion is data
/// flow, not shape: a definition whose use sits in a later suspend segment would be read
/// through a resume edge that no pre-suspend definition dominates, so it parks itself in its
/// slot where it is defined and reloads at every use. A scalar and an aggregate take the same
/// road.
const FlatSpillPlan = struct {
    defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    ty_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Type) = .empty,
    slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,

    fn deinit(self: *FlatSpillPlan, gpa: std.mem.Allocator) void {
        self.defs.deinit(gpa);
        self.ty_of.deinit(gpa);
        self.slot_of.deinit(gpa);
    }
};

/// Emission-order walk over the plan's bodies. Once the structured control flow is flattened,
/// the order in which the emitter lays its members down is the only order in which a
/// definition dominates its uses: a container's child bodies come before the member that
/// follows it. The cross-suspend analysis needs that order before the frame exists, so the
/// walk runs separately from the emitter and must descend into exactly the tags the emitter
/// descends into.
const FlatOrderWalk = struct {
    sema: *const Sema,
    survey: *const CfgSurvey,
    gpa: std.mem.Allocator,
    /// What a lowered try put in its place, so the walk orders the pair rather than the try.
    try_lowered: *const std.AutoHashMapUnmanaged(Air.Inst.Index, FlatTryLowered),
    order: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Station instructions in emission order; segment numbers index this list.
    stations: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Suspend segment of an instruction: the number of stations strictly before it.
    seg_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,

    fn deinit(self: *FlatOrderWalk) void {
        self.order.deinit(self.gpa);
        self.stations.deinit(self.gpa);
        self.seg_of.deinit(self.gpa);
    }

    fn childBodyId(self: *const FlatOrderWalk, owner: Air.Inst.Index, slot: CfgSurvey.Slot) ?u32 {
        for (self.survey.bodies.items, 0..) |info, body_id| {
            const candidate = info.owner orelse continue;
            if (candidate == owner and info.slot == slot) return @intCast(body_id);
        }
        return null;
    }

    fn childBodyIdAux(self: *const FlatOrderWalk, owner: Air.Inst.Index, slot: CfgSurvey.Slot, aux: u32) ?u32 {
        for (self.survey.bodies.items, 0..) |info, body_id| {
            const candidate = info.owner orelse continue;
            if (candidate == owner and info.slot == slot and info.aux_data == aux) return @intCast(body_id);
        }
        return null;
    }

    fn record(self: *FlatOrderWalk, inst: Air.Inst.Index) Zcu.SemaError!void {
        try self.seg_of.put(self.gpa, inst, @intCast(self.stations.items.len));
        try self.order.append(self.gpa, inst);
    }

    fn walk(self: *FlatOrderWalk, body_id: u32) Zcu.SemaError!bool {
        const members = flatCfgBodyRef(self.sema, self.survey, body_id) orelse return false;
        var cursor = members.cursor();
        while (cursor.next()) |inst| {
            switch (tagOf(self.sema, inst)) {
                .z_yield, .@"z_call" => {
                    try self.record(inst);
                    try self.stations.append(self.gpa, inst);
                },
                .block => {
                    try self.record(inst);
                    const child = self.childBodyId(inst, .block_body) orelse return false;
                    if (!try self.walk(child)) return false;
                },
                .dbg_inline_block => {
                    // An inlined call is a block whose body carries the inline debug scope: lay
                    // the body down here and let it hand control back through the same join.
                    try self.record(inst);
                    const child = self.childBodyId(inst, .inline_body) orelse return false;
                    if (!try self.walk(child)) return false;
                },
                .loop => {
                    try self.record(inst);
                    const child = self.childBodyId(inst, .loop_body) orelse return false;
                    if (!try self.walk(child)) return false;
                },
                .cond_br => {
                    try self.record(inst);
                    const then_id = self.childBodyId(inst, .then_body) orelse return false;
                    const else_id = self.childBodyId(inst, .else_body) orelse return false;
                    if (!try self.walk(then_id)) return false;
                    if (!try self.walk(else_id)) return false;
                },
                .switch_br, .loop_switch_br => {
                    try self.record(inst);
                    const unwrapped = airViewOf(self.sema).unwrapSwitch(inst);
                    var case_iter = unwrapped.iterateCases();
                    while (case_iter.next()) |switch_case| {
                        const case_body = self.childBodyIdAux(inst, .case_body, switch_case.idx) orelse return false;
                        if (!try self.walk(case_body)) return false;
                    }
                    const else_body = self.childBodyIdAux(inst, .switch_else, 0) orelse return false;
                    if (!try self.walk(else_body)) return false;
                },
                .@"try", .try_cold, .try_ptr, .try_ptr_cold => {
                    // The instruction was taken apart, so what the walk orders is the pair that
                    // stands in its place; the error path is a body like any other and the
                    // stations inside it take their segments in emission order.
                    const lowered = self.try_lowered.get(inst) orelse return false;
                    try self.record(lowered.flag);
                    try self.record(lowered.payload);
                    const child = self.childBodyId(inst, .try_body) orelse return false;
                    if (!try self.walk(child)) return false;
                },
                else => {
                    if (flatCfgContainerTag(tagOf(self.sema, inst))) return false;
                    try self.record(inst);
                },
            }
        }
        return true;
    }
};

/// Count the reads of `def` that the emitter will lay down: every instruction the walk covers
/// that names it as an operand. The station delivery rules ask this rather than counting delivery
/// shapes, because a consumer that is not a delivery shape (a comparison, an arithmetic step)
/// reads the marker where it stands. Null = the shared walker refused an instruction, which means
/// the caller must decline rather than mis-count.
fn flatCfgCountReads(sema: *Sema, def: Air.Inst.Index) Zcu.SemaError!?u32 {
    var walker = RefWalker{ .sema = sema };
    var count: u32 = 0;
    const live_count: u32 = @intCast(sema.air_instructions.len);
    for (0..live_count) |user_idx| {
        const user: Air.Inst.Index = @enumFromInt(user_idx);
        if (user == def) continue;
        // The body walk drops these, so they read nothing at emission time.
        switch (tagOf(sema, user)) {
            .dbg_var_val, .dbg_var_ptr => continue,
            else => {},
        }
        const found = try flatCfgWalkUser(&walker, user, .{ .find = def });
        if (!found.ok) return null;
        if (found.found) count += 1;
    }
    return count;
}

/// Name the site when a synthesized store hands an `alloc` address to a slot. A local's address
/// is frame storage in its own right, so the redirect never touches the `alloc` itself; storing
/// that address again would keep an operand the body never lays down.
fn flatCfgNoteAllocStore(sema: *Sema, rhs: Air.Inst.Ref, site: []const u8) void {
    const idx = rhs.toIndex() orelse return;
    if (tagOf(sema, idx) != .alloc) return;
    log.debug("flat cfg note=store-of-alloc site={s} idx={d} air_len={d}", .{
        site, @intFromEnum(idx), sema.air_instructions.len,
    });
}

/// Put a flag and a payload read in the place of every try in the walked bodies. Air defines a
/// try as a payload value plus an error road that always returns; the backend would lay that
/// road down itself, with a plain AIR `ret` the actor ABI has to rewrite, so the flat path takes
/// the instruction apart instead. Each consumer is re-pointed at the payload read, which makes
/// the value an ordinary register value the cross-suspend analysis can carry. The instruction
/// itself keeps its shape, so the survey still finds the error path it owns, and the emitter
/// lays the road down with the rest of the body.
fn flatCfgLowerTries(
    pt: Zcu.PerThread,
    sema: *Sema,
    survey: *const CfgSurvey,
    plan: *FlatPlan,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const view = airViewOf(sema);
    const ip = &zcu.intern_pool;
    // No appends while a body slice is borrowed, so the tries are collected first.
    var tries: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer tries.deinit(gpa);
    for (survey.bodies.items, 0..) |_, body_id| {
        const members = flatCfgBodyRef(sema, survey, @intCast(body_id)) orelse return false;
        var cursor = members.cursor();
        while (cursor.next()) |inst| {
            switch (tagOf(sema, inst)) {
                .@"try", .try_cold, .try_ptr, .try_ptr_cold => try tries.append(gpa, inst),
                else => {},
            }
        }
    }
    if (tries.items.len == 0) return true;
    var writer = LowerWriter{ .sema = sema };
    for (tries.items) |inst| {
        const pointer_operand = switch (tagOf(sema, inst)) {
            .try_ptr, .try_ptr_cold => true,
            else => false,
        };
        const data = dataOf(sema, inst);
        const operand: Air.Inst.Ref = if (pointer_operand)
            view.extraData(Air.TryPtr, data.ty_pl.payload).data.ptr
        else
            data.pl_op.operand;
        const result_ty = view.typeOfIndex(inst, ip);
        const flag = try writer.appendInstIndex(.{
            .tag = .is_non_err,
            .data = .{ .un_op = operand },
        });
        const payload = try writer.appendInstIndex(.{
            .tag = if (pointer_operand) .unwrap_errunion_payload_ptr else .unwrap_errunion_payload,
            .data = .{ .ty_op = .{ .ty = Air.internedToRef(result_ty.toIntern()), .operand = operand } },
        });
        try plan.try_lowered.put(gpa, inst, .{ .flag = flag, .payload = payload });
    }
    // The stand-ins are not body members, so the shared walker is handed each candidate user
    // explicitly. A user outside every body is never emitted, and its operand is left alone.
    var walker = RefWalker{ .sema = sema };
    const live_count: u32 = @intCast(sema.air_instructions.len);
    for (tries.items) |inst| {
        const payload = plan.try_lowered.get(inst).?.payload;
        for (0..live_count) |user_idx| {
            const user: Air.Inst.Index = @enumFromInt(user_idx);
            if (user == inst) continue;
            const found = try flatCfgWalkUser(&walker, user, .{ .find = inst });
            if (!found.ok) return false;
            if (!found.found) continue;
            const outcome = try flatCfgWalkUser(&walker, user, .{
                .replace = .{ .old = inst, .new = payload.toRef() },
            });
            if (!outcome.ok) return false;
        }
    }
    return true;
}

/// Derive the spill set from the emission order. Returns false for a shape the shared slot
/// machinery cannot carry, so the caller declines instead of laying down a body that reads a
/// value its resume edge does not define.
fn flatCfgSpillAnalyze(
    pt: Zcu.PerThread,
    sema: *Sema,
    order_walk: *const FlatOrderWalk,
    spill: *FlatSpillPlan,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const view = airViewOf(sema);
    const ip = &zcu.intern_pool;
    const station_count: u32 = @intCast(order_walk.stations.items.len);
    if (station_count == 0) return true;
    var use_segs: std.ArrayListUnmanaged(u32) = .empty;
    defer use_segs.deinit(gpa);
    var walker = RefWalker{ .sema = sema };
    const inst_count: u32 = @intCast(sema.air_instructions.len);
    for (order_walk.order.items) |def| {
        if (!flatCfgRegisterValue(tagOf(sema, def))) continue;
        const def_seg = order_walk.seg_of.get(def) orelse continue;
        // Nothing past the last station can be read through a resume edge.
        if (def_seg >= station_count) continue;
        use_segs.clearRetainingCapacity();
        for (0..inst_count) |user_idx| {
            const user: Air.Inst.Index = @enumFromInt(user_idx);
            if (user == def) continue;
            // An instruction outside the walked bodies is never emitted, so its edges cannot
            // dangle (an abandoned slot is not a body member).
            const use_seg = order_walk.seg_of.get(user) orelse continue;
            if (use_seg <= def_seg) continue;
            const result = try flatCfgWalkUser(&walker, user, .{ .find = def });
            if (!result.ok) return false;
            if (!result.found) continue;
            try use_segs.append(gpa, use_seg);
        }
        if (use_segs.items.len == 0) continue;
        const def_ty = view.typeOfIndex(def, ip);
        if (def_ty.toIntern() == .noreturn_type) return false;
        // A void definition carries no value (a store has no consumers), so a "use" here is
        // an invariant break rather than a slot request.
        if (def_ty.toIntern() == .void_type) continue;
        switch (def_ty.zigTypeTag(zcu)) {
            .int, .float, .comptime_int, .comptime_float, .bool, .@"enum", .error_set,
            .pointer, .optional, .@"union", .@"struct", .array, .vector,
            => {},
            else => return false,
        }
        try spill.ty_of.put(gpa, def, def_ty);
        try spill.defs.append(gpa, def);
    }
    return true;
}

/// Assign labels by walking the survey in body id order. The emit-order assumption is the
/// survey's own: bodies are tabled in depth-first AIR order and each body's members are
/// contiguous, so scanning bodies in id order scans instructions in source order.
fn flatCfgPlanBuild(sema: *const Sema, cfg_survey: *const CfgSurvey) Zcu.SemaError!FlatPlan {
    const gpa = sema.gpa;
    var plan = FlatPlan{};
    errdefer plan.deinit(gpa);
    const tags = sema.air_instructions.items(.tag);
    for (cfg_survey.bodies.items, 0..) |body_info, body_id| {
        // The entry body keeps the pc base (label 0); every other body takes a fresh label.
        try plan.body_label.append(gpa, if (body_id == 0) 0 else plan.label_count);
        if (body_id != 0) plan.label_count += 1;
        if (body_info.slot == .loop_body) {
            if (body_info.owner) |owner| try plan.loop_body_of.put(gpa, owner, @intCast(body_id));
        }
        // The main body carries no owner, so its members come from the view directly; every
        // other body reads back through its owner's payload. No appends happen in this walk,
        // so the borrowed slices stay stable.
        const members = if (body_id == 0)
            airViewOf(sema).getMainBody()
        else
            (surveyBodyMembers(sema, cfg_survey, @intCast(body_id)) orelse continue).get();
        for (members) |inst| {
            const tag = tags[@intFromEnum(inst)];
            if (flatCfgContainerTag(tag)) {
                try plan.after_label.put(gpa, inst, plan.label_count);
                plan.label_count += 1;
            }
            if (tag != .z_yield and tag != .@"z_call") continue;
            try plan.sites.append(gpa, inst);
            try plan.cont_label.put(gpa, inst, plan.label_count);
            plan.label_count += 1;
        }
    }
    return plan;
}

/// Structural self-check over a built plan: the label cursor matches the issued labels, every
/// tabled suspend site resolves to a body, every survey yield carries a continuation, and
/// every branch/fall-through names a label it can reach. A downgraded survey walk leaves
/// bodies unvisited, so the plan would silently miss sites; that is reported rather than
/// papered over. Null = the plan was derived soundly.
fn flatCfgPlanAudit(sema: *const Sema, plan: *const FlatPlan, cfg_survey: *const CfgSurvey) ?[]const u8 {
    if (!cfg_survey.complete) return "survey walk downgraded";
    if (plan.body_label.items.len != cfg_survey.bodies.items.len) return "body label count mismatch";
    if (plan.cont_label.count() != plan.sites.items.len) return "continuation label count mismatch";
    if (plan.label_count != plan.body_label.items.len + plan.after_label.count() + plan.sites.items.len) {
        return "label cursor does not match the issued labels";
    }
    for (plan.sites.items) |site| {
        if (!cfg_survey.body_of.contains(site)) return "suspend site outside every tabled body";
    }
    for (cfg_survey.yields.items) |yield_pos| {
        if (!plan.cont_label.contains(yield_pos.inst)) return "survey yield without a continuation label";
    }
    // Edge resolution: a break names its container's join, a continue names the loop body it
    // jumps back to, and a non-noreturn child body falls through to its owner's join. Anything
    // unresolved would leave the emitter without a branch target.
    const tags = sema.air_instructions.items(.tag);
    for (cfg_survey.bodies.items, 0..) |body_info, body_id| {
        const members = if (body_id == 0)
            airViewOf(sema).getMainBody()
        else
            (surveyBodyMembers(sema, cfg_survey, @intCast(body_id)) orelse continue).get();
        for (members) |inst| {
            switch (tags[@intFromEnum(inst)]) {
                .br => {
                    const target = dataOf(sema, inst).br.block_inst;
                    if (!plan.after_label.contains(target)) return "break without a join label";
                },
                .repeat => {
                    const loop_inst = dataOf(sema, inst).repeat.loop_inst;
                    if (!plan.loop_body_of.contains(loop_inst)) return "continue without a loop body";
                },
                else => {},
            }
        }
        switch (body_info.slot) {
            .main, .block_body, .loop_body => {},
            else => {
                const owner = body_info.owner orelse return "child body without an owner container";
                if (!plan.after_label.contains(owner)) return "body fall-through without a join label";
            },
        }
    }
    return null;
}

/// Where a station's result value lands when it has exactly one consumer and that consumer is a
/// delivery shape: a `ret` reads the function result location, a `br` into a value `block` reads
/// that block's own frame slot, and a store names its destination directly. Every other consumer
/// shape (and every multi-consumer station) takes the caller-side slot instead.
const MarkerTarget = union(enum) {
    result,
    block: Air.Inst.Index,
    /// The single consumer is a store of the result, so the store steps aside for the child's
    /// own write. The instruction is kept because its destination only becomes final after the
    /// prologue redirects it at a frame slot or the caller's result location.
    store: Air.Inst.Index,
};

/// Whether a station result may land in a store's destination instead of through that store.
/// The child writes at its `ret`, which is where the store would have written, so the two agree
/// on what the destination holds and on everything read afterwards. A volatile destination
/// keeps its store, because its write is an observable event with a programmed position. The
/// destination must carry exactly the child's result type, since the child writes it through
/// the ABI's `*anyopaque` result pointer.
fn flatCfgStoreDeliveryOk(pt: Zcu.PerThread, sema: *const Sema, store_inst: Air.Inst.Index, child_r_ty: Type) bool {
    const zcu = pt.zcu;
    const air = airViewOf(sema);
    const dest_ty = air.typeOf(dataOf(sema, store_inst).bin_op.lhs, &zcu.intern_pool);
    if (dest_ty.zigTypeTag(zcu) != .pointer) return false;
    const ptr_info = dest_ty.ptrInfo(zcu);
    if (ptr_info.flags.is_volatile) return false;
    return Type.fromInterned(ptr_info.child).toIntern() == child_r_ty.toIntern();
}

/// Whether a single consumer may take the child's own write instead of the caller-side slot.
/// The child writes through the ABI's `*anyopaque` result pointer, so the destination has to
/// carry exactly the child's result type. AIR types every operand, which already proves the
/// match for the `ret` and `br` shapes, and the store check proves its own case; naming the
/// destination here keeps any mismatch on the slot road rather than writing a wrong type into
/// a location the caller owns.
fn flatCfgDirectDeliveryOk(
    pt: Zcu.PerThread,
    sema: *const Sema,
    target: MarkerTarget,
    child_r_ty: Type,
    result_ty: Type,
) bool {
    return switch (target) {
        .result => result_ty.toIntern() == child_r_ty.toIntern(),
        .block => |block_inst| dataOf(sema, block_inst).ty_pl.ty.toType().toIntern() ==
            child_r_ty.toIntern(),
        .store => |store_inst| flatCfgStoreDeliveryOk(pt, sema, store_inst, child_r_ty),
    };
}

/// How a read placement run ended when it could not finish: either the walk that finds the
/// reads abstained on an instruction, or the walk that replaces one did.
const FlatReadFail = enum { find, rewrite };

/// Find or replace `def` in `user`, station arguments included. The flat path reads a station's
/// operands from the call its marker owns, so a value that reaches one has to be visible here;
/// `visit` alone stops at the marker, and widening it would change the view the shape-driven
/// passes were written against.
fn flatCfgWalkUser(
    walker: *RefWalker,
    user: Air.Inst.Index,
    ctx: RefWalker.VisitContext,
) Zcu.SemaError!RefWalker.VisitResult {
    const direct = try walker.visit(user, ctx);
    if (!direct.ok) return direct;
    const args = walker.visitStationArgs(user, ctx);
    return .{ .ok = args.ok, .found = direct.found or args.found };
}

/// A station copies its operands into the child frame from the plan, and the emitter reads that
/// copy, so a rewritten operand has to reach it as well. The copy exists because the live argument
/// slice points into `air_extra`, which the emitter itself appends to: a slice held across those
/// appends would dangle.
fn flatCfgRelinkSiteArgs(
    site_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, ZSite),
    def: Air.Inst.Index,
    replacement: Air.Inst.Ref,
) void {
    var site_it = site_of.valueIterator();
    while (site_it.next()) |site| {
        for (site.args.items) |*arg_slot| {
            const arg_idx = arg_slot.toIndexAllowNone() orelse continue;
            if (arg_idx == def) arg_slot.* = replacement;
        }
    }
}

/// Replace every read of `def` with a `load` from `slot_ptr`, placed right where the read
/// stands, so the load shares the arm with its consumer and no join can route around it. Only an
/// instruction the walk lays down can dangle, and a `br` into a container is that container's
/// delivery rather than a read of its result. `slot_ptr` must already stand in the prologue.
fn flatCfgPlaceReads(
    sema: *Sema,
    writer: *LowerWriter,
    use_loads: *std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)),
    site_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, ZSite),
    order_walk: *const FlatOrderWalk,
    def: Air.Inst.Index,
    def_ty: Type,
    slot_ptr: Air.Inst.Index,
    gpa: std.mem.Allocator,
) Zcu.SemaError!?FlatReadFail {
    const live_count: u32 = @intCast(sema.air_instructions.len);
    var walker = RefWalker{ .sema = sema };
    for (0..live_count) |user_idx| {
        const user: Air.Inst.Index = @enumFromInt(user_idx);
        if (user == def) continue;
        if (!order_walk.seg_of.contains(user)) continue;
        switch (tagOf(sema, user)) {
            .dbg_var_val, .dbg_var_ptr => continue,
            .br => if (dataOf(sema, user).br.block_inst == def) continue,
            else => {},
        }
        const found = try flatCfgWalkUser(&walker, user, .{ .find = def });
        if (!found.ok) return .find;
        if (!found.found) continue;
        const load = try writer.appendLoad(Air.internedToRef(def_ty.toIntern()), slot_ptr.toRef());
        const entry = try use_loads.getOrPut(gpa, user);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.append(gpa, load);
        const outcome = try flatCfgWalkUser(&walker, user, .{
            .replace = .{ .old = def, .new = load.toRef() },
        });
        if (!outcome.ok) return .rewrite;
        // The plan's copy mirrors the station's own call, so only a read placed for that station
        // may stand in for it: another user's read can sit past a terminator and never be laid
        // down, which would leave the setup storing a dangling operand.
        if (site_of.contains(user)) flatCfgRelinkSiteArgs(site_of, def, load.toRef());
    }
    return null;
}

/// Live body handle for a survey body id; body 0 is the main body, every other body reads
/// back through its owner. Returns a handle, never a slice: callers iterate with `cursor()` so
/// appends cannot dangle the iteration.
fn flatCfgBodyRef(sema: *const Sema, survey: *const CfgSurvey, body_id: u32) ?BodyRef {
    if (body_id == 0) return bodyRefOf(sema, airViewOf(sema).getMainBody());
    return surveyBodyMembers(sema, survey, body_id);
}

/// Recursive emission over a plan. One walk covers every body the plan can hold: `block`
/// bodies inline, `cond_br` arms as branches, stations cut at each marker, and `br`/`ret`
/// handing the value to the shared result location. A shape that would need a second value
/// slot, rematerialization, a loop back-edge or an error-union container declines; the
/// caller's snapshot restores and the existing pipeline keeps it. `emitBody` reports whether
/// the body terminated on every path.
const FlatCfgEmitter = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    gpa: std.mem.Allocator,
    writer: LowerWriter,
    cfg_survey: *const CfgSurvey,
    plan: *const FlatPlan,
    base_refs: BaseRefs,
    frame_access: FrameAccess,
    /// Null for a void body: there is no result location to hand a child.
    result_ptr: ?ResultPointer,
    result_ty: Type,
    /// Null for a leaf body: no `z_call` site exists, so the frame carries no child union.
    child_ty: ?Type,
    task_arg_ref: Air.Inst.Ref,
    child_slot: u32,
    done_id: u32,
    exit_id: u32,
    /// Label cursor for the continuation that follows a station inside its own body; these
    /// are local to the flat body and never enter the dispatch table.
    next_label: u32,
    /// Real Task layout of this z_fn, for the cancel guard. A body with no station never reads
    /// it, so a miss only forbids a station body.
    task_ty: ?Type,
    site_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, ZSite),
    block_slot: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    /// Frame slot a station result lands in when no single delivery shape can carry it; the
    /// child writes it and every consumer reads it.
    station_slot: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    marker_target: *const std.AutoHashMapUnmanaged(Air.Inst.Index, MarkerTarget),
    /// Stores a station result already filled, so the walk drops them.
    dropped_store: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    body: std.ArrayListUnmanaged(Air.Inst.Index),
    /// Yield sites whose resume value has no runtime bits, so the resume head can be skipped.
    value_free_yields: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    /// Frame slot a yield's resume value lands in. The driver stores the argument into the task
    /// before dispatching here, so the resume head fills the slot and every consumer reads it.
    yield_slot: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    /// Store that parks a cross-suspend definition into its slot, laid down right after the
    /// definition itself.
    def_store: *const std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index),
    /// Loads that bring a parked value back, keyed by the instruction that uses it. A use sits
    /// on roads that no station continuation dominates, so it reads the slot where it stands.
    use_loads: *const std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)),

    fn childBodyId(self: *FlatCfgEmitter, owner: Air.Inst.Index, slot: CfgSurvey.Slot) ?u32 {
        for (self.cfg_survey.bodies.items, 0..) |info, body_id| {
            const candidate = info.owner orelse continue;
            if (candidate == owner and info.slot == slot) return @intCast(body_id);
        }
        return null;
    }

    /// Switch containers table one body per case (`aux_data` = case index) plus the else
    /// body, so the case bodies need the index in the lookup.
    fn childBodyIdAux(self: *FlatCfgEmitter, owner: Air.Inst.Index, slot: CfgSurvey.Slot, aux: u32) ?u32 {
        for (self.cfg_survey.bodies.items, 0..) |info, body_id| {
            const candidate = info.owner orelse continue;
            if (candidate == owner and info.slot == slot and info.aux_data == aux) return @intCast(body_id);
        }
        return null;
    }

    fn bodyRef(self: *FlatCfgEmitter, body_id: u32) ?BodyRef {
        return flatCfgBodyRef(self.sema, self.cfg_survey, body_id);
    }

    /// Append an instruction together with the reads the cross-suspend analysis placed for it.
    /// The member hook in `emitBody` does this while walking a body; a stand-in the lowering
    /// created is not a member, so its reads have to travel with it.
    fn appendWithReads(self: *FlatCfgEmitter, inst: Air.Inst.Index) Zcu.SemaError!void {
        if (self.use_loads.get(inst)) |loads| try self.body.appendSlice(self.gpa, loads.items);
        try self.body.append(self.gpa, inst);
    }

    fn emitLabel(self: *FlatCfgEmitter, id: u32) Zcu.SemaError!void {
        try self.body.append(self.gpa, try self.writer.appendZLabel(id));
    }

    /// True when an instruction names storage, i.e. its type has runtime value bits. A
    /// `noreturn` container is the shape of a loop that never leaves; it delivers nothing.
    fn isValueCarrier(self: *FlatCfgEmitter, inst: Air.Inst.Index) bool {
        const ty = dataOf(self.sema, inst).ty_pl.ty.toType().toIntern();
        return ty != .void_type and ty != .noreturn_type;
    }

    /// Pointer to a value `block`'s own frame slot. The slot list is built with the frame, and
    /// every non-void block reachable from the walk is in it, so a miss is an invariant break.
    fn blockPtr(self: *FlatCfgEmitter, block_inst: Air.Inst.Index) Zcu.SemaError!Air.Inst.Index {
        const slot = self.block_slot.get(block_inst) orelse unreachable;
        const block_ty = dataOf(self.sema, block_inst).ty_pl.ty.toType();
        const ptr_ty_ref = Air.internedToRef((try self.pt.singleMutPtrType(block_ty)).toIntern());
        return try self.writer.appendFieldPtr(ptr_ty_ref, self.frame_access.casted_idx.toRef(), slot);
    }

    /// Pointer a station hands the child for its result: the caller-side frame slot when no
    /// single delivery shape can carry it, the shape's own location otherwise, and the function
    /// result location by default.
    fn deliveryPtr(self: *FlatCfgEmitter, marker: Air.Inst.Index) Zcu.SemaError!?Air.Inst.Ref {
        if (self.station_slot.get(marker)) |slot| {
            const site = self.site_of.get(marker) orelse unreachable;
            const ptr_ty_ref = Air.internedToRef((try self.pt.singleMutPtrType(site.child_r_ty)).toIntern());
            const slot_ptr = try self.writer.appendFieldPtr(ptr_ty_ref, self.frame_access.casted_idx.toRef(), slot);
            try self.body.append(self.gpa, slot_ptr);
            return slot_ptr.toRef();
        }
        if (self.result_ptr == null) return null;
        const target = self.marker_target.get(marker) orelse return self.result_ptr.?.ref;
        return switch (target) {
            .result => self.result_ptr.?.ref,
            .block => |block_inst| blk: {
                const slot_ptr = try self.blockPtr(block_inst);
                try self.body.append(self.gpa, slot_ptr);
                break :blk slot_ptr.toRef();
            },
            // Read now, not at plan time: the prologue has redirected this destination at a
            // frame slot or the caller's result location, and the child writes straight there.
            .store => |store_inst| dataOf(self.sema, store_inst).bin_op.lhs,
        };
    }

    /// The done road of a station checks the task's cancel flag before any of the caller's own
    /// code runs (spec 5.5.4). A pending cancel cuts the rest of this body, exactly as the
    /// planted segment guard does on the comp road; without it a cancel-driven resume ran the
    /// effectful tail (counter bumps, global stores) after the cancel request.
    fn emitCancelGuard(self: *FlatCfgEmitter, cont_label: u32) Zcu.SemaError!void {
        const task_ty = self.task_ty orelse unreachable;
        const bool_ref = Air.internedToRef(.bool_type);
        const bool_ptr_ref = Air.internedToRef((try self.pt.singleMutPtrType(Type.fromInterned(.bool_type))).toIntern());
        const task_ptr_ref = Air.internedToRef((try self.pt.singleMutPtrType(task_ty)).toIntern());
        const task_cast = try self.writer.appendBitcast(task_ptr_ref, self.task_arg_ref);
        const cancel_ptr = try self.writer.appendFieldPtr(bool_ptr_ref, task_cast.toRef(), z_task_field_canceling);
        const cancel_load = try self.writer.appendLoad(bool_ref, cancel_ptr.toRef());
        try self.body.appendSlice(self.gpa, &.{ task_cast, cancel_ptr, cancel_load });
        try self.body.append(self.gpa, try self.writer.appendZCondBr(cancel_load.toRef(), self.done_id, cont_label));
    }

    /// Read a yield's resume value out of the task and park it in the frame slot the plan
    /// reserved. The driver sets the state to `.resuming` and stores the argument into the
    /// payload before it dispatches, so the payload is current on every resume; consumers then
    /// read the slot where they stand, exactly as they read a station or container result, and
    /// the slot survives any further suspend in between.
    fn emitYieldResumeHead(self: *FlatCfgEmitter, inst: Air.Inst.Index, slot: u32) Zcu.SemaError!bool {
        const task_ty = self.task_ty orelse return false;
        const yield_ty = dataOf(self.sema, inst).ty_op.ty.toType();
        const state_ty = task_ty.fieldType(@as(usize, z_task_field_state), self.pt.zcu);
        const task_ptr = try self.writer.appendBitcast(
            Air.internedToRef((try self.pt.singleMutPtrType(task_ty)).toIntern()),
            self.task_arg_ref,
        );
        const state_ptr = try self.writer.appendFieldPtr(
            Air.internedToRef((try self.pt.singleMutPtrType(state_ty)).toIntern()),
            task_ptr.toRef(),
            z_task_field_state,
        );
        const yield_ptr_ref = Air.internedToRef((try self.pt.singleMutPtrType(yield_ty)).toIntern());
        // The resuming payload is the state union's third field (running, yielded, resuming,
        // done, canceled), so the field index names it directly.
        const payload_ptr = try self.writer.appendInstIndex(.{
            .tag = .struct_field_ptr_index_2,
            .data = .{ .ty_op = .{ .ty = yield_ptr_ref, .operand = state_ptr.toRef() } },
        });
        const payload_load = try self.writer.appendLoad(Air.internedToRef(yield_ty.toIntern()), payload_ptr.toRef());
        const slot_ptr = try self.writer.appendFieldPtr(yield_ptr_ref, self.frame_access.casted_idx.toRef(), slot);
        const slot_store = try self.writer.appendStore(slot_ptr.toRef(), payload_load.toRef());
        try self.body.appendSlice(self.gpa, &.{
            task_ptr, state_ptr, payload_ptr, payload_load, slot_ptr, slot_store,
        });
        return true;
    }

    /// Cut one station: first entry resets the child counter and writes the parameters, the
    /// continuation label is the dynamic resume target, and the call either parks the actor
    /// (yielded) or falls into the done tail. The child writes the shared result location, so
    /// the marker needs no load on this side.
    fn emitStation(self: *FlatCfgEmitter, marker: Air.Inst.Index, after_label: u32) Zcu.SemaError!bool {
        const site = self.site_of.get(marker) orelse {
            log.debug("flat cfg decline step=station-site", .{});
            return false;
        };
        const cont_id = self.plan.cont_label.get(marker) orelse {
            log.debug("flat cfg decline step=station-cont", .{});
            return false;
        };
        const child_ty = self.child_ty orelse {
            log.debug("flat cfg decline step=station-child", .{});
            return false;
        };
        const child_mut_ty_ref = Air.internedToRef((try self.pt.singleMutPtrType(child_ty)).toIntern());
        const child_mut_site_ref = Air.internedToRef((try self.pt.singleMutPtrType(site.child_ty)).toIntern());
        const setup_ptr = try self.writer.appendFieldPtr(child_mut_ty_ref, self.frame_access.casted_idx.toRef(), self.child_slot);
        const setup_typed = try self.writer.appendBitcast(child_mut_site_ref, setup_ptr.toRef());
        const setup_pc_ptr = try self.writer.appendFieldPtr(self.base_refs.u32_ptr_ref, setup_typed.toRef(), z_frame_field_pc);
        const setup_pc_store = try self.writer.appendStore(setup_pc_ptr.toRef(), self.base_refs.zero_u32);
        try self.body.appendSlice(self.gpa, &.{ setup_ptr, setup_typed, setup_pc_ptr, setup_pc_store });
        for (site.args.items, 0..) |arg_ref, arg_pos| {
            const param_ty = Type.fromInterned(site.ptypes.items[arg_pos]);
            const param_ptr = try self.writer.appendFieldPtr(
                Air.internedToRef((try self.pt.singleMutPtrType(param_ty)).toIntern()),
                setup_typed.toRef(),
                @intCast(1 + arg_pos),
            );
            const param_store = try self.writer.appendStore(param_ptr.toRef(), arg_ref);
            flatCfgNoteAllocStore(self.sema, arg_ref, "station-param");
            try self.body.appendSlice(self.gpa, &.{ param_ptr, param_store });
        }
        // The dynamic edge enters at the continuation, so the child frame pointer is derived
        // again on this side of the label instead of borrowing the setup's value.
        try self.emitLabel(cont_id);
        const resume_ptr = try self.writer.appendFieldPtr(child_mut_ty_ref, self.frame_access.casted_idx.toRef(), self.child_slot);
        const resume_typed = try self.writer.appendBitcast(child_mut_site_ref, resume_ptr.toRef());
        const child_any = try self.writer.appendBitcast(self.base_refs.anyopaque_ptr_ref, resume_typed.toRef());
        const delivery_ptr = try self.deliveryPtr(marker);
        // A void result reaches the child as a null pointer, so it stores nothing; the rest of
        // the delivery material only exists when there is a location to fill.
        const result_any: ?Air.Inst.Index = if (delivery_ptr) |ptr|
            try self.writer.appendBitcast(self.base_refs.anyopaque_ptr_ref, ptr)
        else
            null;
        const result_opt: ?Air.Inst.Index = if (result_any) |any|
            try self.writer.appendWrapOptional(self.base_refs.opt_anyopaque_ref, any.toRef())
        else
            null;
        const result_arg: Air.Inst.Ref = if (result_opt) |opt| opt.toRef() else self.base_refs.null_opt;
        // The dynamic edge enters at the continuation, so the call's operands have to be read on
        // this side of the label: a value defined before the station does not dominate a block
        // the dispatch jumps into, which is what the flat verifier rejects and what LLVM refuses
        // to compile outright. The setup above wrote every argument into the child frame's
        // parameter slots, so read them back from there -- on a resume that is the first drive's
        // value, exactly the one the shape-driven path passes back on its re-call.
        var call_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
        defer call_args.deinit(self.gpa);
        var arg_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer arg_body.deinit(self.gpa);
        for (site.args.items, 0..) |_, arg_pos| {
            const param_ty = Type.fromInterned(site.ptypes.items[arg_pos]);
            const param_ptr = try self.writer.appendFieldPtr(
                Air.internedToRef((try self.pt.singleMutPtrType(param_ty)).toIntern()),
                resume_typed.toRef(),
                @intCast(1 + arg_pos),
            );
            const param_load = try self.writer.appendLoad(Air.internedToRef(param_ty.toIntern()), param_ptr.toRef());
            try arg_body.appendSlice(self.gpa, &.{ param_ptr, param_load });
            try call_args.append(self.gpa, param_load.toRef());
        }
        const call = try compChildCall(
            self.pt,
            self.sema,
            &self.writer,
            site.callee_ref,
            call_args.items,
            self.task_arg_ref,
            child_any.toRef(),
            result_arg,
        );
        const cmp = try self.writer.appendCmpEq(call.toRef(), self.base_refs.yielded_ref);
        const resume_addr = try self.writer.appendZLabelAddr(cont_id, self.base_refs.usize_ref);
        const pc_offset = try self.writer.appendSub(resume_addr.toRef(), self.frame_access.base_idx.toRef());
        const pc_offset32 = try self.writer.appendTrunc(self.base_refs.u32_ref, pc_offset.toRef());
        const pc_field = try self.writer.appendFieldPtr(self.base_refs.u32_ptr_ref, self.frame_access.casted_idx.toRef(), z_frame_field_pc);
        const pc_store = try self.writer.appendStore(pc_field.toRef(), pc_offset32.toRef());
        try self.body.appendSlice(self.gpa, &.{ resume_ptr, resume_typed, child_any });
        try self.body.appendSlice(self.gpa, arg_body.items);
        if (result_any) |any| try self.body.append(self.gpa, any);
        if (result_opt) |opt| try self.body.append(self.gpa, opt);
        try self.body.appendSlice(self.gpa, &.{
            call, cmp, resume_addr, pc_offset, pc_offset32, pc_field, pc_store,
        });
        // The call either parked the actor or fell through with the child done; both roads end
        // at the continuation, where the values a later segment reads are read where they are
        // used. The done road passes the cancel guard first.
        const guard_label = self.next_label;
        self.next_label += 1;
        try self.body.append(self.gpa, try self.writer.appendZCondBr(cmp.toRef(), self.exit_id, guard_label));
        try self.emitLabel(guard_label);
        try self.emitCancelGuard(after_label);
        return true;
    }

    fn emitBody(self: *FlatCfgEmitter, body_id: u32, join: ?u32) Zcu.SemaError!bool {
        if (body_id != 0) try self.emitLabel(self.plan.body_label.items[body_id]);
        const members = self.bodyRef(body_id) orelse return false;
        // Emitting grows `air_extra`; the cursor re-derives the body base on every read, so the
        // loop never holds a borrowed slice across an append.
        var members_cursor = members.cursor();
        while (members_cursor.next()) |inst| {
            // A cross-suspend value is read back right where it is used: the load stands in the
            // same body as the use, which no arm or join can route around.
            if (self.use_loads.get(inst)) |loads| try self.body.appendSlice(self.gpa, loads.items);
            switch (tagOf(self.sema, inst)) {
                .arg => {},
                // A debug record that names a value has no code and would dangle once the
                // container that produced the value is flattened away. An inlined call's
                // parameter record belongs to the inline scope the backend opens around the
                // body, which the flat walk never enters, so laying it down here would claim an
                // argument number in the enclosing scope.
                .dbg_var_val, .dbg_var_ptr, .dbg_arg_inline => {},
                .dbg_stmt, .dbg_empty_stmt => {
                    try self.body.append(self.gpa, inst);
                },
                // Frame framing: the prologue redirected every use at a slot pointer (or the
                // caller's result location), so the originals carry no code of their own.
                .alloc, .ret_ptr => {},
                .block => {
                    const child_id = self.childBodyId(inst, .block_body) orelse {
                        log.debug("flat cfg decline step=body-walk-block-body", .{});
                        return false;
                    };
                    const block_join = self.plan.after_label.get(inst) orelse {
                        log.debug("flat cfg decline step=body-walk-block-join", .{});
                        return false;
                    };
                    if (!try self.emitBody(child_id, block_join)) return false;
                    try self.emitLabel(block_join);
                },
                .dbg_inline_block => {
                    const child_id = self.childBodyId(inst, .inline_body) orelse {
                        log.debug("flat cfg decline step=body-walk-inline-body", .{});
                        return false;
                    };
                    const inline_join = self.plan.after_label.get(inst) orelse {
                        log.debug("flat cfg decline step=body-walk-inline-join", .{});
                        return false;
                    };
                    if (!try self.emitBody(child_id, inline_join)) return false;
                    try self.emitLabel(inline_join);
                },
                .cond_br => {
                    const then_id = self.childBodyId(inst, .then_body) orelse {
                        log.debug("flat cfg decline step=body-walk-then-body", .{});
                        return false;
                    };
                    const else_id = self.childBodyId(inst, .else_body) orelse {
                        log.debug("flat cfg decline step=body-walk-else-body", .{});
                        return false;
                    };
                    const cond = dataOf(self.sema, inst).pl_op.operand;
                    if (cond.toIndexAllowNone()) |cond_idx| {
                        // A cross-suspend value would need a load this walk cannot place.
                        if (self.site_of.contains(cond_idx)) {
                            log.debug("flat cfg decline step=body-walk-cond-site", .{});
                            return false;
                        }
                    }
                    const branch = try self.writer.appendZCondBr(cond, self.plan.body_label.items[then_id], self.plan.body_label.items[else_id]);
                    try self.body.append(self.gpa, branch);
                    // A cond_br is a terminator, and its arms continue after it, which is this
                    // body's own continuation.
                    if (!try self.emitBody(then_id, join)) return false;
                    if (!try self.emitBody(else_id, join)) return false;
                    return true;
                },
                .@"try", .try_cold, .try_ptr, .try_ptr_cold => {
                    // The two halves laid down here are the ones the lowering put in this
                    // instruction's place. The payload read comes before the branch so it
                    // dominates the road that carries the value on, and a set flag means the
                    // operand holds no error, so the fall-through road is the one that stays.
                    // The error road is a body that returns, so its delivery is the walk's
                    // usual `ret` rewrite.
                    const lowered = self.plan.try_lowered.get(inst) orelse {
                        log.debug("flat cfg decline step=body-walk-try-lowered", .{});
                        return false;
                    };
                    const try_body_id = self.childBodyId(inst, .try_body) orelse {
                        log.debug("flat cfg decline step=body-walk-try-body", .{});
                        return false;
                    };
                    const try_join = self.plan.after_label.get(inst) orelse {
                        log.debug("flat cfg decline step=body-walk-try-join", .{});
                        return false;
                    };
                    const cont = self.next_label;
                    self.next_label += 1;
                    // The stand-ins are not body members, so the reads the analysis placed for
                    // them arrive with them rather than through the member hook above.
                    try self.appendWithReads(lowered.flag);
                    try self.appendWithReads(lowered.payload);
                    if (self.def_store.get(lowered.payload)) |store| try self.body.append(self.gpa, store);
                    const branch = try self.writer.appendZCondBr(
                        lowered.flag.toRef(),
                        cont,
                        self.plan.body_label.items[try_body_id],
                    );
                    try self.body.append(self.gpa, branch);
                    if (!try self.emitBody(try_body_id, try_join)) return false;
                    try self.emitLabel(try_join);
                    try self.emitLabel(cont);
                },
                .@"z_call" => {
                    const after_label = self.next_label;
                    self.next_label += 1;
                    if (!try self.emitStation(inst, after_label)) return false;
                    try self.emitLabel(after_label);
                },
                // A yield parks the actor at the static exit tail after recording the
                // continuation; the driver re-enters it through the pc dispatch.
                .z_yield => {
                    const cont_id = self.plan.cont_label.get(inst) orelse {
                        log.debug("flat cfg decline step=body-walk-yield-cont", .{});
                        return false;
                    };
                    const slot = self.yield_slot.get(inst);
                    if (slot == null and !self.value_free_yields.contains(inst)) {
                        log.debug("flat cfg decline step=body-walk-yield-value", .{});
                        return false;
                    }
                    const resume_addr = try self.writer.appendZLabelAddr(cont_id, self.base_refs.usize_ref);
                    const pc_offset = try self.writer.appendSub(resume_addr.toRef(), self.frame_access.base_idx.toRef());
                    const pc_offset32 = try self.writer.appendTrunc(self.base_refs.u32_ref, pc_offset.toRef());
                    const pc_store = try self.writer.appendStore(self.frame_access.pc_ptr_idx.toRef(), pc_offset32.toRef());
                    try self.body.appendSlice(self.gpa, &.{ resume_addr, pc_offset, pc_offset32, pc_store });
                    // The park path leaves the body; the values a later segment reads are read
                    // where they are used, on either road.
                    try self.body.append(self.gpa, try self.writer.appendZBr(self.exit_id));
                    try self.emitLabel(cont_id);
                    if (slot) |slot_index| {
                        if (!try self.emitYieldResumeHead(inst, slot_index)) {
                            log.debug("flat cfg decline step=body-walk-yield-task", .{});
                            return false;
                        }
                    }
                },
                // A loop body is entered by falling into it and re-entered from the `repeat` at
                // its own tail; a resume edge jumps to the continuation inside it. The join a
                // `br` breaks out to is the container's own after label, where the members that
                // follow the loop resume.
                .loop => {
                    const child_id = self.childBodyId(inst, .loop_body) orelse {
                        log.debug("flat cfg decline step=body-walk-loop-body", .{});
                        return false;
                    };
                    const loop_join = self.plan.after_label.get(inst) orelse {
                        log.debug("flat cfg decline step=body-walk-loop-join", .{});
                        return false;
                    };
                    // The tail of a loop body is a `repeat`, so a fall-through would repeat;
                    // the survey already rejects a body that ends any other way.
                    if (!try self.emitBody(child_id, self.plan.body_label.items[child_id])) return false;
                    try self.emitLabel(loop_join);
                },
                .repeat => {
                    const loop_inst = dataOf(self.sema, inst).repeat.loop_inst;
                    const loop_body_id = self.plan.loop_body_of.get(loop_inst) orelse {
                        log.debug("flat cfg decline step=body-walk-repeat", .{});
                        return false;
                    };
                    try self.body.append(self.gpa, try self.writer.appendZBr(self.plan.body_label.items[loop_body_id]));
                    return true;
                },
                .br => {
                    const br_data = dataOf(self.sema, inst).br;
                    const target_block = br_data.block_inst;
                    if (self.isValueCarrier(target_block)) {
                        // A station writes the block's slot itself; every other source is a
                        // value in hand, so it is copied into the slot here. A `yield` is a
                        // station that writes nothing, so it is left alone as well.
                        const from_station = if (br_data.operand.toIndexAllowNone()) |operand_idx|
                            self.site_of.contains(operand_idx) or tagOf(self.sema, operand_idx) == .z_yield
                        else
                            false;
                        if (!from_station) {
                            const slot_ptr = try self.blockPtr(target_block);
                            const store = try self.writer.appendStore(slot_ptr.toRef(), br_data.operand);
                            flatCfgNoteAllocStore(self.sema, br_data.operand, "block-value");
                            try self.body.appendSlice(self.gpa, &.{ slot_ptr, store });
                        }
                    }
                    const target = self.plan.after_label.get(target_block) orelse {
                        log.debug("flat cfg decline step=body-walk-br-join", .{});
                        return false;
                    };
                    try self.body.append(self.gpa, try self.writer.appendZBr(target));
                    return true;
                },
                .ret, .ret_safe, .ret_load => {
                    const operand = dataOf(self.sema, inst).un_op;
                    if (tagOf(self.sema, inst) == .ret_load) {
                        // The composite went through `ret_ptr`, which the prologue redirected
                        // at the caller's result location, so the value is already in place.
                    } else if (operand == .void_value) {
                        // Void result: the driver reads no value.
                    } else if (operand.toIndexAllowNone()) |operand_idx| {
                        if (self.site_of.contains(operand_idx) or tagOf(self.sema, operand_idx) == .z_yield) {
                            // A call wrote the result location directly. A yield is a station
                            // too, but one that writes nothing: a yield whose resume value has
                            // runtime bits already declined in the body walk, so a yield reads
                            // here only when there are no bits to store.
                        } else {
                            // A definition from an earlier segment, and a container's own
                            // result, both reach this instruction as the read the rewrite
                            // placed at it, so the value is in hand and dominates here.
                            const result_ptr = self.result_ptr orelse {
                                log.debug("flat cfg decline step=body-walk-ret-result", .{});
                                return false;
                            };
                            const store = try self.writer.appendStore(result_ptr.ref, operand);
                            flatCfgNoteAllocStore(self.sema, operand, "ret-deliver");
                            try self.body.append(self.gpa, store);
                        }
                    } else {
                        const result_ptr = self.result_ptr orelse {
                            log.debug("flat cfg decline step=body-walk-ret-result", .{});
                            return false;
                        };
                        const store = try self.writer.appendStore(result_ptr.ref, operand);
                        flatCfgNoteAllocStore(self.sema, operand, "ret-deliver");
                        try self.body.append(self.gpa, store);
                    }
                    try self.body.append(self.gpa, try self.writer.appendZBr(self.done_id));
                    return true;
                },
                .switch_br, .loop_switch_br => {
                    // Collect the case plan first: emitting appends to `air_extra`, which would
                    // move the switch's borrowed item slices.
                    var case_body_ids: std.ArrayListUnmanaged(u32) = .empty;
                    defer case_body_ids.deinit(self.gpa);
                    var case_item_counts: std.ArrayListUnmanaged(u32) = .empty;
                    defer case_item_counts.deinit(self.gpa);
                    var case_items: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
                    defer case_items.deinit(self.gpa);
                    var case_range_counts: std.ArrayListUnmanaged(u32) = .empty;
                    defer case_range_counts.deinit(self.gpa);
                    var case_ranges: std.ArrayListUnmanaged([2]Air.Inst.Ref) = .empty;
                    defer case_ranges.deinit(self.gpa);
                    var else_body_id: u32 = undefined;
                    {
                        const unwrapped = airViewOf(self.sema).unwrapSwitch(inst);
                        var case_iter = unwrapped.iterateCases();
                        while (case_iter.next()) |switch_case| {
                            const case_body = self.childBodyIdAux(inst, .case_body, switch_case.idx) orelse {
                                log.debug("flat cfg decline step=body-walk-switch-case", .{});
                                return false;
                            };
                            try case_body_ids.append(self.gpa, case_body);
                            try case_item_counts.append(self.gpa, @intCast(switch_case.items.len));
                            try case_items.appendSlice(self.gpa, switch_case.items);
                            try case_range_counts.append(self.gpa, @intCast(switch_case.ranges.len));
                            try case_ranges.appendSlice(self.gpa, switch_case.ranges);
                        }
                        else_body_id = self.childBodyIdAux(inst, .switch_else, 0) orelse {
                            log.debug("flat cfg decline step=body-walk-switch-else", .{});
                            return false;
                        };
                    }
                    var switch_operand = dataOf(self.sema, inst).pl_op.operand;
                    if (switch_operand.toIndexAllowNone()) |operand_idx| {
                        // A station result has no register to compare against: it would need a
                        // delivery location of its own first. Everything else arrives as a real
                        // value, a read the operand rewrite placed included.
                        if (self.site_of.contains(operand_idx)) {
                            log.debug("flat cfg decline step=body-walk-switch-operand", .{});
                            return false;
                        }
                    }
                    var item_cursor: usize = 0;
                    var range_cursor: usize = 0;
                    for (case_body_ids.items, case_item_counts.items, case_range_counts.items) |case_body, count, range_count| {
                        const case_label = self.plan.body_label.items[case_body];
                        for (case_items.items[item_cursor..][0..count]) |item| {
                            const cmp = try self.writer.appendCmpEq(switch_operand, item);
                            const miss_label = self.next_label;
                            self.next_label += 1;
                            try self.body.appendSlice(self.gpa, &.{
                                cmp,
                                try self.writer.appendZCondBr(cmp.toRef(), case_label, miss_label),
                            });
                            try self.emitLabel(miss_label);
                        }
                        item_cursor += count;
                        // A range case is an inclusive interval, so it takes two comparisons the
                        // case label sees as one condition: the same chain shape as an item, with
                        // the conjunction standing in for the equality. Emitting one comparison
                        // per range and leaving the case order alone keeps first-match-wins.
                        for (case_ranges.items[range_cursor..][0..range_count]) |range| {
                            const cmp_lo = try self.writer.appendCmpGte(switch_operand, range[0]);
                            const cmp_hi = try self.writer.appendCmpLte(switch_operand, range[1]);
                            const both = try self.writer.appendBoolAnd(cmp_lo.toRef(), cmp_hi.toRef());
                            const miss_label = self.next_label;
                            self.next_label += 1;
                            try self.body.appendSlice(self.gpa, &.{
                                cmp_lo,
                                cmp_hi,
                                both,
                                try self.writer.appendZCondBr(both.toRef(), case_label, miss_label),
                            });
                            try self.emitLabel(miss_label);
                        }
                        range_cursor += range_count;
                    }
                    try self.body.append(self.gpa, try self.writer.appendZBr(self.plan.body_label.items[else_body_id]));
                    for (case_body_ids.items) |case_body| {
                        if (!try self.emitBody(case_body, join)) return false;
                    }
                    if (!try self.emitBody(else_body_id, join)) return false;
                    return true;
                },
                // A store whose value a station already delivered into that destination: the
                // child wrote it, so the store itself carries no code.
                .store, .store_safe => {
                    if (!self.dropped_store.contains(inst)) try self.body.append(self.gpa, inst);
                },
                else => {
                    // A container this slice does not lay down (loop/try and friends) would
                    // leave its child body unattached; the alloc-likes and markers need their
                    // own framing. Every other value instruction keeps the source position
                    // (the operand rewriter already points it at its storage).
                    if (flatCfgContainerTag(tagOf(self.sema, inst))) {
                        log.debug("flat cfg decline step=body-walk-container tag={s}", .{@tagName(tagOf(self.sema, inst))});
                        return false;
                    }
                    switch (tagOf(self.sema, inst)) {
                        .trap, .unreach => {
                            // A terminator with no successor: lay the instruction itself down
                            // where it stands and stop, the way `ret` and `repeat` do. The
                            // plan's own CFG already treats both as terminators, so there is no
                            // fall-through edge to honour and the members that follow are dead.
                            // Lowering verbatim keeps the distinction the backend draws: a trap
                            // aborts, and an unreachable path is UB rather than a quiet return
                            // into the driver.
                            try self.body.append(self.gpa, inst);
                            return true;
                        },
                        .inferred_alloc, .inferred_alloc_comptime,
                        .z_spawn, .z_resume, .z_cancel, .z_task, .z_task_ty,
                        => {
                            log.debug("flat cfg decline step=body-walk-tag tag={s}", .{@tagName(tagOf(self.sema, inst))});
                            return false;
                        },
                        else => {
                            try self.body.append(self.gpa, inst);
                            // A cross-suspend definition parks itself right here, while its value
                            // is in hand and no road has left the definition behind yet.
                            if (self.def_store.get(inst)) |store| try self.body.append(self.gpa, store);
                        },
                    }
                },
            }
        }
        // A child body hands control back to its join, which the caller names. The function body
        // has none: a fall-through there simply continues into the tail the caller appends right
        // after the body, so nothing needs to be branched to.
        const target = join orelse return true;
        try self.body.append(self.gpa, try self.writer.appendZBr(target));
        return true;
    }
};

/// Collect the blocks a flat block hands control to: the label a `z_br` names, both labels of a
/// `z_condbr`, the dispatch table of a `z_indirectbr`, or simply the next block when the block
/// runs off its end. A label the pass never laid down contributes no edge.
fn flatCfgBlockTargets(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    starts: []const u32,
    label_block: *const std.AutoHashMapUnmanaged(u32, u32),
    block: u32,
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u32),
) !void {
    const lo: usize = starts[block];
    const hi: usize = if (block + 1 < starts.len) starts[block + 1] else body.len;
    const view = airViewOf(sema);
    var pos = lo;
    while (pos < hi) : (pos += 1) {
        const inst = body[pos];
        const data = dataOf(sema, inst);
        switch (tagOf(sema, inst)) {
            .z_br => {
                const id = view.extraData(Air.ZBr, data.ty_pl.payload).data.id;
                if (label_block.get(id)) |target| try out.append(gpa, target);
                return;
            },
            .z_condbr => {
                const extra = view.extraData(Air.ZCondBr, data.pl_op.payload).data;
                if (label_block.get(extra.t_id)) |target| try out.append(gpa, target);
                if (label_block.get(extra.f_id)) |target| try out.append(gpa, target);
                return;
            },
            .z_indirectbr => {
                const extra = view.extraData(Air.ZIndirectBr, data.pl_op.payload).data;
                // The dispatch table trails the payload struct inside extra.
                const ids_start: usize = data.pl_op.payload +
                    @sizeOf(Air.ZIndirectBr) / @sizeOf(u32);
                const ids = sema.air_extra.items[ids_start .. ids_start + @as(usize, extra.ids_len)];
                for (ids) |id| {
                    if (label_block.get(id)) |target| try out.append(gpa, target);
                }
                return;
            },
            .ret, .ret_safe, .ret_load, .unreach, .trap => return,
            else => {},
        }
    }
    // No terminator: control runs into the block that follows.
    if (block + 1 < starts.len) try out.append(gpa, block + 1);
}

/// Check one emitted flat body before the pass commits it: every instruction lands exactly once,
/// and every instruction an operand names is already defined on every road that reaches the use.
/// The backend reports a broken module without naming the body; declining here keeps the failure
/// inside the pass, where the caller falls back to the old path.
fn flatCfgVerifyBody(sema: *Sema, body: []const Air.Inst.Index, gpa: std.mem.Allocator) !bool {
    if (body.len == 0) return true;
    var starts: std.ArrayListUnmanaged(u32) = .empty;
    defer starts.deinit(gpa);
    var pos_block = try gpa.alloc(u32, body.len);
    defer gpa.free(pos_block);
    var label_block: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer label_block.deinit(gpa);
    const view = airViewOf(sema);
    // A label opens a block; everything up to the next label belongs to it.
    try starts.append(gpa, 0);
    for (body, 0..) |inst, pos| {
        const tag = tagOf(sema, inst);
        if (tag == .z_label and pos != 0) try starts.append(gpa, @intCast(pos));
        const block: u32 = @intCast(starts.items.len - 1);
        pos_block[pos] = block;
        if (tag == .z_label) {
            const id = view.extraData(Air.ZLabel, dataOf(sema, inst).ty_pl.payload).data.id;
            try label_block.put(gpa, id, block);
        }
    }
    const block_count = starts.items.len;
    // Every instruction is laid down once: a second copy would hand the backend two definitions
    // of one value, and its uses would follow whichever copy came first.
    var seen: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer seen.deinit(gpa);
    for (body) |inst| {
        const entry = try seen.getOrPut(gpa, inst);
        if (entry.found_existing) {
            log.debug("flat cfg decline step=emit-verify-duplicate tag={s}", .{@tagName(tagOf(sema, inst))});
            return false;
        }
    }
    // Dominance, one block at a time: the entry reaches every block except those whose roads all
    // pass through the block in hand, so a road left open marks a block it does not dominate.
    var dominates = try gpa.alloc(std.DynamicBitSetUnmanaged, block_count);
    defer {
        for (dominates) |*set| set.deinit(gpa);
        gpa.free(dominates);
    }
    var reachable = try std.DynamicBitSetUnmanaged.initEmpty(gpa, block_count);
    defer reachable.deinit(gpa);
    var work: std.ArrayListUnmanaged(u32) = .empty;
    defer work.deinit(gpa);
    var succ: std.ArrayListUnmanaged(u32) = .empty;
    defer succ.deinit(gpa);
    for (dominates, 0..) |*set, dominated| {
        set.* = try std.DynamicBitSetUnmanaged.initEmpty(gpa, block_count);
        reachable.unsetAll();
        work.clearRetainingCapacity();
        reachable.set(0);
        try work.append(gpa, 0);
        var cursor: usize = 0;
        while (cursor < work.items.len) : (cursor += 1) {
            const block = work.items[cursor];
            if (block == dominated) continue; // cut this block's outgoing edges
            succ.clearRetainingCapacity();
            try flatCfgBlockTargets(sema, body, starts.items, &label_block, block, gpa, &succ);
            for (succ.items) |target| {
                if (reachable.isSet(target)) continue;
                reachable.set(target);
                try work.append(gpa, target);
            }
        }
        // What stays out of reach once this block cannot be left is what it dominates.
        for (0..block_count) |block| {
            if (!reachable.isSet(block)) set.set(block);
        }
    }
    // Walk every block with the definitions visible at each instruction: the ones in blocks that
    // dominate it, plus the ones already laid down in the block itself.
    var visible: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer visible.deinit(gpa);
    var walker = RefWalker{ .sema = sema };
    for (0..block_count) |block| {
        visible.clearRetainingCapacity();
        for (body, 0..) |inst, pos| {
            // A label address is a constant expression, so it stands wherever it is named.
            if (tagOf(sema, inst) == .z_labeladdr) {
                try visible.put(gpa, inst, {});
                continue;
            }
            const def_block = pos_block[pos];
            if (def_block == block) continue;
            if (!dominates[def_block].isSet(block)) continue;
            try visible.put(gpa, inst, {});
        }
        for (body, 0..) |inst, pos| {
            if (pos_block[pos] != block) continue;
            const result = try walker.visit(inst, .{ .verify = &visible });
            if (!result.ok) {
                for (0..sema.air_instructions.len) |candidate_usize| {
                    const candidate: Air.Inst.Index = @enumFromInt(candidate_usize);
                    if (visible.contains(candidate)) continue;
                    const hit = try walker.visit(inst, .{ .find = candidate });
                    if (!hit.found) continue;
                    log.debug("flat cfg decline step=emit-verify-operand ref={d} tag={s} user={s} user_pos={d}", .{
                        candidate_usize, @tagName(tagOf(sema, candidate)), @tagName(tagOf(sema, inst)), pos,
                    });
                    // A store names two operands and the walker may read only one of them, so the
                    // shape it was handed has to be on the record: a low AIR index is a source
                    // instruction, one past the end of the body at plan time is synthesized
                    // material that captured an operand before the redirect ran.
                    switch (tagOf(sema, inst)) {
                        .store, .store_safe => {
                            const bin = dataOf(sema, inst).bin_op;
                            log.debug("flat cfg verify-store air={d} air_len={d} ptr={s} value={s}", .{
                                @intFromEnum(inst),
                                sema.air_instructions.len,
                                if (bin.lhs.toIndex()) |idx| @tagName(tagOf(sema, idx)) else "const",
                                if (bin.rhs.toIndex()) |idx| @tagName(tagOf(sema, idx)) else "const",
                            });
                        },
                        else => {},
                    }
                    var def_pos: usize = body.len;
                    var def_block: u32 = std.math.maxInt(u32);
                    for (body, 0..) |item, item_pos| {
                        if (item != candidate) continue;
                        def_pos = item_pos;
                        def_block = pos_block[item_pos];
                    }
                    log.debug("flat cfg decline step=emit-verify-place def_pos={d} use_pos={d} def_block={d} use_block={d}", .{
                        def_pos, pos, def_block, block,
                    });
                    break;
                }
                log.debug("flat cfg decline step=emit-verify-dominance tag={s} block={d}", .{
                    @tagName(tagOf(sema, inst)), block,
                });
                return false;
            }
            if (tagOf(sema, inst) == .z_label) continue;
            try visible.put(gpa, inst, {});
        }
    }
    return true;
}

/// The true Task type of a z_fn: the hidden task parameter erases to `*anyopaque`, so its layout
/// is unusable and the registry has to supply the real one. Registered per function, per owner,
/// or per generic owner; a miss means the registration never happened, and a caller that needs
/// the layout has to decline rather than guess.
fn zFnTaskType(zcu: *Zcu, func_index: InternPool.Index) ?Type {
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    if (zcu.z_fn_task_types.get(func_index)) |task_idx| return Type.fromInterned(task_idx);
    const func = zcu.funcInfo(func_index);
    if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |task_idx|
        return Type.fromInterned(task_idx);
    if (func.generic_owner != .none) {
        const generic_owner_nav = zcu.funcInfo(func.generic_owner).owner_nav;
        if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(generic_owner_nav)))) |task_idx|
            return Type.fromInterned(task_idx);
    }
    return null;
}

/// Emit one function from its plan: the prologue (frame access, result pointer, parameter
/// loads, entry dispatch) lands first, then the recursive walk lays the bodies down. Both run
/// under the caller's snapshot, so any decline leaves the AIR as it was.
fn flatCfgEmitPlan(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const view = airViewOf(sema);
    // The body length before this pass appends anything: an AIR index at or past it names
    // material this pass synthesized, which is what tells a missed redirect from a late one.
    log.debug("flat cfg plan func={} air_len={}", .{ func_index, sema.air_instructions.len });

    // ---- Plan layer (read-only) ----
    var cfg_survey = CfgSurvey{};
    defer cfg_survey.deinit(gpa);
    try cfg_survey.run(sema, func_index, view.getMainBody());
    if (!cfg_survey.complete) return false;
    var plan = try flatCfgPlanBuild(sema, &cfg_survey);
    defer plan.deinit(gpa);
    if (flatCfgPlanAudit(sema, &plan, &cfg_survey) != null) return false;

    // ---- Scope gate (no appends before this point) ----
    const actor_ty = actorRetTyOf(zcu) orelse {
        log.debug("flat cfg decline step=no-actor", .{});
        return false;
    };
    const owner_nav = zcu.funcInfo(func_index).owner_nav;
    const generic_owner = zcu.funcInfo(func_index).generic_owner;
    const user_ret = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_user_ret_types.get(func_index)) |ret_idx| break :blk ret_idx;
        if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(owner_nav)))) |ret_idx|
            break :blk ret_idx;
        if (generic_owner != .none) {
            const generic_owner_nav = zcu.funcInfo(generic_owner).owner_nav;
            if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(generic_owner_nav)))) |ret_idx|
                break :blk ret_idx;
        }
        break :blk null;
    };
    const result_ty = Type.fromInterned(user_ret orelse {
        log.debug("flat cfg decline step=no-ret-ty", .{});
        return false;
    });
    // A void result has no location to hand a child: such a body passes no result pointer at
    // all, so the delivery material below is built on demand rather than declining.
    const void_result = result_ty.toIntern() == .void_type;
    // The prologue re-emits the parameter loads and the return pointer, and the walker
    // rewrites every argument use; the body walk skips `.arg` and the value-carrying debug
    // records, so what remains is a plan over blocks and branches.
    var main_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer main_owned.deinit(gpa);
    try main_owned.appendSlice(gpa, view.getMainBody());
    const main = main_owned.items;
    if (main.len == 0) {
        log.debug("flat cfg decline step=empty-main", .{});
        return false;
    }
    // Hidden parameters follow the user parameters (task, frame, result).
    var user_args: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer user_args.deinit(gpa);
    var task_arg: Air.Inst.Index = undefined;
    var frame_arg: Air.Inst.Index = undefined;
    var result_arg: Air.Inst.Index = undefined;
    {
        var arg_count: u32 = 0;
        for (main) |inst| {
            if (tagOf(sema, inst) == .arg) arg_count += 1;
        }
        if (arg_count < z_hidden_param_count) {
            log.debug("flat cfg decline step=arg-count count={d}", .{arg_count});
            return false;
        }
        const user_count = arg_count - z_hidden_param_count;
        var seen: u32 = 0;
        for (main) |inst| {
            if (tagOf(sema, inst) != .arg) continue;
            seen += 1;
            if (seen <= user_count) try user_args.append(gpa, inst)
            else if (seen == user_count + 1) task_arg = inst
            else if (seen == user_count + 2) frame_arg = inst
            else if (seen == user_count + 3) result_arg = inst;
        }
    }
    // `@task()` reads the body's own task pointer, which the actor ABI already passes as a
    // hidden parameter: rewrite the marker into the bitcast that names it, the same rewrite the
    // leaf makes, so the walk lays it down as an ordinary value and the cross-suspend analysis
    // sees a value rather than a marker.
    {
        var task_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer task_defs.deinit(gpa);
        try collectBodyTagged(sema, .z_task, &task_defs, gpa);
        for (task_defs.items) |inst| {
            const ty = dataOf(sema, inst).ty_op.ty;
            setTag(sema, inst, .bitcast);
            dataPtrOf(sema, inst).* = .{ .ty_op = .{ .ty = ty, .operand = task_arg.toRef() } };
        }
    }
    // Decode every station up front: the emitter needs the callee and the argument types, and
    // the decode itself can decline. A marker is the only value that crosses a suspend, and
    // every station writes the shared result location, so the child result type must be the
    // function's own result type.
    var site_of: std.AutoHashMapUnmanaged(Air.Inst.Index, ZSite) = .empty;
    var yield_count: u32 = 0;
    defer {
        var site_it = site_of.valueIterator();
        while (site_it.next()) |site| {
            site.args.deinit(gpa);
            site.ptypes.deinit(gpa);
        }
        site_of.deinit(gpa);
    }
    for (cfg_survey.bodies.items, 0..) |_, body_id| {
        const members = flatCfgBodyRef(sema, &cfg_survey, @intCast(body_id)) orelse {
            log.debug("flat cfg decline step=body-members body={d}", .{body_id});
            return false;
        };
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            if (tagOf(sema, inst) == .z_yield) yield_count += 1;
            if (tagOf(sema, inst) != .@"z_call") continue;
            const site = try decodeStationSite(pt, sema, inst) orelse {
                log.debug("flat cfg decline step=decode", .{});
                return false;
            };
            try site_of.put(gpa, inst, site);
        }
    }
    if (site_of.count() == 0 and yield_count == 0) {
        log.debug("flat cfg decline step=no-stations", .{});
        return false;
    }
    // Every non-void `block` owns a frame slot, so a block result never aliases the function
    // result and may have any type. The slots are collected before the frame because the var
    // group has to be appended before the child slot.
    var value_blocks: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer value_blocks.deinit(gpa);
    var block_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer block_slot.deinit(gpa);
    // A station's done road checks the task's cancel flag, so the flat body needs the real Task
    // layout: without the registry entry there is no field to read, and an unguarded station
    // would run the caller's effectful tail after a cancel request.
    const task_ty_opt = zFnTaskType(zcu, func_index);
    if (site_of.count() != 0 and task_ty_opt == null) {
        log.debug("flat cfg decline step=task-ty", .{});
        return false;
    }
    // A station result is a value like any other. When it has exactly one consumer and that
    // consumer is a delivery shape, the child writes that location itself and no material is
    // needed. Otherwise the result lands in a caller-side frame slot and every consumer reads
    // the slot back where it stands, which covers any number of consumers and any consumer
    // shape. A result with no runtime bits has nothing to park, so it needs the single consumer
    // the delivery material knows.
    var marker_target: std.AutoHashMapUnmanaged(Air.Inst.Index, MarkerTarget) = .empty;
    defer marker_target.deinit(gpa);
    // Stores a station result already filled, so the walk drops them instead of overwriting the
    // delivered value with the register one.
    var dropped_store: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer dropped_store.deinit(gpa);
    var station_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer station_slot.deinit(gpa);
    var station_slot_req: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer station_slot_req.deinit(gpa);
    {
        var marker_it = site_of.keyIterator();
        while (marker_it.next()) |marker| {
            var target: ?MarkerTarget = null;
            var uses: u32 = 0;
            for (cfg_survey.bodies.items, 0..) |_, body_id| {
                const members = flatCfgBodyRef(sema, &cfg_survey, @intCast(body_id)) orelse continue;
                var member_cursor = members.cursor();
                while (member_cursor.next()) |inst| {
                    const tag = tagOf(sema, inst);
                    const operand_ref: Air.Inst.Ref = switch (tag) {
                        .br => dataOf(sema, inst).br.operand,
                        .ret, .ret_safe => dataOf(sema, inst).un_op,
                        // Only the stored value counts: a result used as the address of a store
                        // names no destination to deliver into.
                        .store, .store_safe => dataOf(sema, inst).bin_op.rhs,
                        else => continue,
                    };
                    const operand_idx = operand_ref.toIndexAllowNone() orelse continue;
                    if (operand_idx != marker.*) continue;
                    uses += 1;
                    target = switch (tag) {
                        .br => .{ .block = dataOf(sema, inst).br.block_inst },
                        .ret, .ret_safe => .result,
                        .store, .store_safe => .{ .store = inst },
                        else => unreachable,
                    };
                }
            }
            const marker_site = site_of.get(marker.*).?;
            // A child whose result type is `void` returns no value at all: it needs no delivery
            // location and no slot, and the walk lays down its `br` or `ret` without material
            // whatever the consumer count is.
            if (marker_site.child_r_ty.toIntern() == .void_type) continue;
            // The direct write below serves exactly one consumer, so it stands only when the
            // delivery shape above is the *only* read: another consumer would keep reading the
            // marker itself, which nothing lays down.
            const all_reads = try flatCfgCountReads(sema, marker.*) orelse {
                log.debug("flat cfg decline step=marker-reads", .{});
                return false;
            };
            if (uses == 1 and all_reads == 1) {
                const resolved = target.?;
                // A shape the direct write cannot serve drops to the slot below.
                if (flatCfgDirectDeliveryOk(pt, sema, resolved, marker_site.child_r_ty, result_ty)) {
                    if (resolved == .store) try dropped_store.put(gpa, resolved.store, {});
                    try marker_target.put(gpa, marker.*, resolved);
                    continue;
                }
            }
            if (!marker_site.child_r_ty.hasRuntimeBits(zcu)) {
                // A result with no bits and no consumer needs no delivery location at all; the
                // remaining consumer shapes are the ones the walk handles without material.
                if (uses == 0) continue;
                log.debug("flat cfg decline step=marker-use count={d}", .{uses});
                return false;
            }
            try station_slot_req.append(gpa, marker.*);
        }
        for (cfg_survey.bodies.items, 0..) |_, body_id| {
            const members = flatCfgBodyRef(sema, &cfg_survey, @intCast(body_id)) orelse continue;
            var member_cursor = members.cursor();
            while (member_cursor.next()) |inst| {
                const tag = tagOf(sema, inst);
                // A loop that produces a value delivers it through the `br` that breaks out,
                // exactly as a `block` delivers its own, and an inlined call's body is a block
                // in every way that matters here. A `noreturn` container never breaks
                // out, so it holds no storage at all.
                switch (tag) {
                    .block, .loop, .dbg_inline_block => {},
                    else => continue,
                }
                const block_ty = dataOf(sema, inst).ty_pl.ty.toType().toIntern();
                if (block_ty == .void_type or block_ty == .noreturn_type) continue;
                try value_blocks.append(gpa, inst);
            }
        }
    }
    // Locals and the return pointer are function-level storage: every `alloc` takes a frame
    // slot and `ret_ptr` becomes the caller's result location, so both survive a suspend and
    // neither needs per-value spill reasoning. The prologue redirects their uses; the body walk
    // skips the originals. A yield whose resume value has runtime bits is a value like any
    // other: the resume head reads it out of the task into a slot of its own.
    var alloc_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer alloc_insts.deinit(gpa);
    var alloc_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer alloc_slot.deinit(gpa);
    var ret_ptr_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer ret_ptr_insts.deinit(gpa);
    var value_free_yields: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer value_free_yields.deinit(gpa);
    var yield_slot_req: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer yield_slot_req.deinit(gpa);
    var yield_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer yield_slot.deinit(gpa);
    for (cfg_survey.bodies.items, 0..) |_, body_id| {
        const members = flatCfgBodyRef(sema, &cfg_survey, @intCast(body_id)) orelse continue;
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            switch (tagOf(sema, inst)) {
                .alloc => try alloc_insts.append(gpa, inst),
                .ret_ptr => try ret_ptr_insts.append(gpa, inst),
                .z_yield => {
                    if (dataOf(sema, inst).ty_op.ty.toType().hasRuntimeBits(zcu)) {
                        try yield_slot_req.append(gpa, inst);
                    } else {
                        try value_free_yields.put(gpa, inst, {});
                    }
                },
                else => {},
            }
        }
    }
    // A valued yield reads the resume payload out of the task, so its body needs the same real
    // Task layout the cancel guard reads; without the registry entry there is no field to read.
    if (yield_slot_req.items.len != 0 and task_ty_opt == null) {
        log.debug("flat cfg decline step=yield-task-ty", .{});
        return false;
    }
    // ---- Cross-suspend analysis (read-only) ----
    // A value the walk keeps in a register must not be read across a station: the resume edge
    // enters at a continuation label that no pre-suspend definition dominates. Deriving the
    // plan from the emission order makes the criterion data flow rather than shape, so a
    // scalar and an aggregate take the same road. Runs before the frame, because the slots it
    // asks for are part of the layout.
    var order_walk = FlatOrderWalk{
        .sema = sema,
        .survey = &cfg_survey,
        .gpa = gpa,
        .try_lowered = &plan.try_lowered,
    };
    defer order_walk.deinit();
    if (!try flatCfgLowerTries(pt, sema, &cfg_survey, &plan)) {
        log.debug("flat cfg decline step=try-lower", .{});
        return false;
    }
    if (!try order_walk.walk(0)) {
        log.debug("flat cfg decline step=order-walk", .{});
        return false;
    }
    var spill = FlatSpillPlan{};
    defer spill.deinit(gpa);
    if (!try flatCfgSpillAnalyze(pt, sema, &order_walk, &spill)) {
        log.debug("flat cfg decline step=spill-type", .{});
        return false;
    }
    // One shared child slot: a child is done before its parent proceeds, so stations never
    // overlap. The slot is sized for the largest child frame and every station re-derives its own
    // frame pointer by bitcast, so a body may call children whose frames differ. A frame that
    // needs more alignment than the winner has would leave the slot under-aligned, so that mix
    // keeps the old path. A leaf has no station at all, so the union is absent rather than empty.
    const child_ty_max: ?Type = blk: {
        var max_child: ?Type = null;
        var site_it = site_of.valueIterator();
        while (site_it.next()) |site| max_child = maxUnionTy(max_child, site.child_ty, zcu);
        if (max_child) |slot_ty| {
            const slot_align = slot_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            var align_it = site_of.valueIterator();
            while (align_it.next()) |site| {
                const child_align = site.child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
                if (child_align > slot_align) {
                    log.debug("flat cfg decline step=child-type-align", .{});
                    return false;
                }
            }
        }
        break :blk max_child;
    };

    // ---- Mutation point ----
    const base_refs = try BaseRefs.derive(pt, actor_ty);
    var frame = FrameLayout{};
    defer frame.deinit(gpa);
    const frame_ty: Type = blk: {
        try frame.appendPc(gpa);
        for (user_args.items) |arg_inst| {
            try frame.appendParam(gpa, dataOf(sema, arg_inst).arg.ty.toType().toIntern());
        }
        for (value_blocks.items) |inst| {
            const slot = try frame.appendVar(gpa, dataOf(sema, inst).ty_pl.ty.toType().toIntern());
            try block_slot.put(gpa, inst, slot);
        }
        for (alloc_insts.items) |inst| {
            const slot = try frame.appendVar(gpa, dataOf(sema, inst).ty.childType(zcu).toIntern());
            try alloc_slot.put(gpa, inst, slot);
        }
        for (station_slot_req.items) |marker| {
            const marker_site = site_of.get(marker).?;
            const slot = try frame.appendVar(gpa, marker_site.child_r_ty.toIntern());
            try station_slot.put(gpa, marker, slot);
        }
        for (yield_slot_req.items) |inst| {
            const slot = try frame.appendVar(gpa, dataOf(sema, inst).ty_op.ty.toType().toIntern());
            try yield_slot.put(gpa, inst, slot);
        }
        if (child_ty_max) |child_ty| _ = try frame.appendChild(gpa, child_ty.toIntern());
        for (spill.defs.items) |def| {
            const slot = try frame.appendSpillLike(gpa, spill.ty_of.get(def).?.toIntern());
            try spill.slot_of.put(gpa, def, slot);
        }
        break :blk try frame.tupleType(gpa, pt);
    };
    const frame_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(frame_ty)).toIntern());
    const child_slot = if (frame.has_child) frame.childSlot() else 0;
    var writer = LowerWriter{ .sema = sema };
    var z_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_main.deinit(gpa);
    // The argument instructions are the parameters' definitions; the frame access below reads
    // them, so they are emitted first and the body walk skips them.
    for (main) |inst| {
        if (tagOf(sema, inst) == .arg) try z_main.append(gpa, inst);
    }
    const frame_access = try emitFrameAccess(&writer, frame_ptr_ref, frame_arg.toRef(), base_refs.u32_ptr_ref, base_refs.usize_ref);
    const casted_idx = frame_access.casted_idx;
    const base_idx = frame_access.base_idx;
    try z_main.appendSlice(gpa, &.{ casted_idx, base_idx, frame_access.pc_ptr_idx });
    // The result pointer is the shared delivery location; a void body has none, so it emits no
    // material and its stations hand the child nothing.
    const result_ptr: ?ResultPointer = if (void_result) null else try emitResultPointer(
        pt,
        &writer,
        base_refs.anyopaque_ptr_ref,
        result_arg.toRef(),
        result_ty,
    );
    if (result_ptr) |ptr| try z_main.appendSlice(gpa, &ptr.insts);
    // Parameters take the frame: load each slot and swap every use. Runs before any label or
    // dispatch, because the operand walker declines unknown tags (`z_label`/`z_indirectbr`
    // among them) and would otherwise refuse the rewrite.
    {
        var walker = RefWalker{ .sema = sema };
        var param_idx: u32 = 0;
        for (main) |arg_inst| {
            if (tagOf(sema, arg_inst) != .arg) continue;
            param_idx += 1;
            if (param_idx > user_args.items.len) break;
            const param = try emitParamLoad(pt, &writer, casted_idx, arg_inst, param_idx);
            try z_main.appendSlice(gpa, &.{ param.field_ptr, param.load });
            const inst_count: u32 = @intCast(sema.air_instructions.len);
            for (0..inst_count) |j| {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == arg_inst) continue;
                const outcome = try walker.visit(user, .{
                    .replace = .{ .old = arg_inst, .new = param.load.toRef() },
                });
                if (!outcome.ok) {
                    log.debug("flat cfg decline step=rewrite", .{});
                    return false;
                }
            }
            var site_it = site_of.valueIterator();
            while (site_it.next()) |site| {
                for (site.args.items) |*arg_slot| {
                    if (arg_slot.toIndexAllowNone()) |arg_idx| {
                        if (arg_idx == arg_inst) arg_slot.* = param.load.toRef();
                    }
                }
            }
        }
    }
    // Locals and the return pointer: uses are redirected at the prologue material (a frame
    // slot pointer, or the caller's result location) before any label or dispatch lands, since
    // `RefWalker` declines the `z_*` operand shapes.
    {
        var walker = RefWalker{ .sema = sema };
        const inst_count: u32 = @intCast(sema.air_instructions.len);
        for (alloc_insts.items) |alloc_inst| {
            const slot_ptr = try writer.appendFieldPtr(
                Air.internedToRef(dataOf(sema, alloc_inst).ty.toIntern()),
                casted_idx.toRef(),
                alloc_slot.get(alloc_inst).?,
            );
            try z_main.append(gpa, slot_ptr);
            // The station arguments are a copy the emitter reads later, so they need the same
            // redirect: a body that hands a local's address to a child would otherwise pass the
            // `alloc` the body never lays down.
            {
                var site_it = site_of.valueIterator();
                while (site_it.next()) |site| {
                    for (site.args.items) |*arg_slot| {
                        if (arg_slot.toIndexAllowNone()) |arg_idx| {
                            if (arg_idx == alloc_inst) arg_slot.* = slot_ptr.toRef();
                        }
                    }
                }
            }
            for (0..inst_count) |j| {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == alloc_inst) continue;
                const outcome = try walker.visit(user, .{
                    .replace = .{ .old = alloc_inst, .new = slot_ptr.toRef() },
                });
                if (!outcome.ok) {
                    log.debug("flat cfg decline step=alloc-rewrite", .{});
                    return false;
                }
            }
        }
        // A return pointer only exists for a composite result, so a void body never carries
        // one; the absent result location is therefore never needed here.
        if (ret_ptr_insts.items.len != 0 and result_ptr == null) {
            log.debug("flat cfg decline step=ret-ptr-void", .{});
            return false;
        }
        for (ret_ptr_insts.items) |ret_ptr_inst| {
            {
                var site_it = site_of.valueIterator();
                while (site_it.next()) |site| {
                    for (site.args.items) |*arg_slot| {
                        if (arg_slot.toIndexAllowNone()) |arg_idx| {
                            if (arg_idx == ret_ptr_inst) arg_slot.* = result_ptr.?.ref;
                        }
                    }
                }
            }
            for (0..inst_count) |j| {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == ret_ptr_inst) continue;
                const outcome = try walker.visit(user, .{
                    .replace = .{ .old = ret_ptr_inst, .new = result_ptr.?.ref },
                });
                if (!outcome.ok) {
                    log.debug("flat cfg decline step=ret-ptr-rewrite", .{});
                    return false;
                }
            }
        }
    }
    // Cross-suspend values: a parked definition takes a frame slot pointer issued in the
    // prologue, a store laid down right after the definition, and a load placed at every use
    // that sits in a later segment. The definition dominates its uses, so the store runs on
    // every road that reaches one; the slot pointer keeps every such load valid.
    var use_loads: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty;
    defer {
        var load_it = use_loads.valueIterator();
        while (load_it.next()) |loads| loads.deinit(gpa);
        use_loads.deinit(gpa);
    }
    var def_store: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty;
    defer def_store.deinit(gpa);
    if (spill.defs.items.len != 0) {
        // The rewrite below walks only the instructions that existed before the material was
        // created; the material itself carries no cross-suspend operand.
        const live_count: u32 = @intCast(sema.air_instructions.len);
        for (spill.defs.items) |def| {
            const slot = spill.slot_of.get(def).?;
            const def_ty = spill.ty_of.get(def).?;
            const slot_ptr = try writer.appendFieldPtr(
                Air.internedToRef((try pt.singleMutPtrType(def_ty)).toIntern()),
                casted_idx.toRef(),
                slot,
            );
            try z_main.append(gpa, slot_ptr);
            const store = try writer.appendStore(slot_ptr.toRef(), def.toRef());
            flatCfgNoteAllocStore(sema, def.toRef(), "spill-def");
            try def_store.put(gpa, def, store);
            const def_seg = order_walk.seg_of.get(def).?;
            var spill_walker = RefWalker{ .sema = sema };
            for (0..live_count) |user_idx| {
                const user: Air.Inst.Index = @enumFromInt(user_idx);
                if (user == def) continue;
                const use_seg = order_walk.seg_of.get(user) orelse continue;
                if (use_seg <= def_seg) continue;
                const found = try flatCfgWalkUser(&spill_walker, user, .{ .find = def });
                if (!found.ok) {
                    log.debug("flat cfg decline step=spill-find", .{});
                    return false;
                }
                if (!found.found) continue;
                const load = try writer.appendLoad(Air.internedToRef(def_ty.toIntern()), slot_ptr.toRef());
                const entry = try use_loads.getOrPut(gpa, user);
                if (!entry.found_existing) entry.value_ptr.* = .empty;
                try entry.value_ptr.append(gpa, load);
                const outcome = try flatCfgWalkUser(&spill_walker, user, .{
                    .replace = .{ .old = def, .new = load.toRef() },
                });
                if (!outcome.ok) {
                    log.debug("flat cfg decline step=spill-rewrite", .{});
                    return false;
                }
                if (site_of.contains(user)) flatCfgRelinkSiteArgs(&site_of, def, load.toRef());
            }
        }
    }
    // A value-carrying container delivers its result into its own frame slot, and a station's
    // result lands in the caller-side slot the frame reserved for it. Both are then values like
    // any other: every consumer reads the slot back where it stands, so the read shares the arm
    // with its consumer and no join can route around it. The slot pointers are issued in the
    // prologue, so a read stays valid across a suspend as well.
    for (value_blocks.items) |block_inst| {
        const slot = block_slot.get(block_inst).?;
        const block_ty = dataOf(sema, block_inst).ty_pl.ty.toType();
        const slot_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(block_ty)).toIntern()),
            casted_idx.toRef(),
            slot,
        );
        try z_main.append(gpa, slot_ptr);
        if (try flatCfgPlaceReads(sema, &writer, &use_loads, &site_of, &order_walk, block_inst, block_ty, slot_ptr, gpa)) |fail| {
            log.debug("flat cfg decline step=block-{s}", .{@tagName(fail)});
            return false;
        }
    }
    for (station_slot_req.items) |marker| {
        const marker_site = site_of.get(marker).?;
        const slot = station_slot.get(marker).?;
        const station_ty = marker_site.child_r_ty;
        const slot_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(station_ty)).toIntern()),
            casted_idx.toRef(),
            slot,
        );
        try z_main.append(gpa, slot_ptr);
        if (try flatCfgPlaceReads(sema, &writer, &use_loads, &site_of, &order_walk, marker, station_ty, slot_ptr, gpa)) |fail| {
            log.debug("flat cfg decline step=station-{s}", .{@tagName(fail)});
            return false;
        }
    }
    // A resume value is delivered out of band (the driver put it in the task), so it has no
    // consumer to write for: the slot pointer stands in the prologue and every consumer reads
    // the slot where it stands.
    for (yield_slot_req.items) |inst| {
        const yield_ty = dataOf(sema, inst).ty_op.ty.toType();
        const slot = yield_slot.get(inst).?;
        const slot_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(yield_ty)).toIntern()),
            casted_idx.toRef(),
            slot,
        );
        try z_main.append(gpa, slot_ptr);
        if (try flatCfgPlaceReads(sema, &writer, &use_loads, &site_of, &order_walk, inst, yield_ty, slot_ptr, gpa)) |fail| {
            log.debug("flat cfg decline step=yield-{s}", .{@tagName(fail)});
            return false;
        }
    }
    // Entry dispatch: the pc addresses a continuation directly, so the table is the entry
    // label plus every continuation.
    var dispatch_ids: std.ArrayListUnmanaged(u32) = .empty;
    defer dispatch_ids.deinit(gpa);
    try dispatch_ids.append(gpa, 0);
    for (plan.sites.items) |site| try dispatch_ids.append(gpa, plan.cont_label.get(site).?);
    const entry = try emitEntryDispatch(&writer, frame_access.pc_ptr_idx.toRef(), base_idx.toRef(), base_refs.u32_ref, base_refs.usize_ref, dispatch_ids.items);
    try z_main.appendSlice(gpa, &.{ entry.pc_idx, entry.pc_wide_idx, entry.jump_target_idx, entry.dispatch_idx });
    try z_main.append(gpa, try writer.appendZLabel(0));
    // Recursive emission: the prologue has laid down the shared material, and the walk lays
    // down the bodies from the plan. Every step runs under the caller's snapshot, so a decline
    // anywhere leaves the AIR as it was.
    var emitter = FlatCfgEmitter{
        .pt = pt,
        .sema = sema,
        .gpa = gpa,
        .writer = writer,
        .cfg_survey = &cfg_survey,
        .plan = &plan,
        .base_refs = base_refs,
        .frame_access = frame_access,
        .result_ptr = result_ptr,
        .result_ty = result_ty,
        .child_ty = child_ty_max,
        .task_arg_ref = task_arg.toRef(),
        .child_slot = child_slot,
        .done_id = plan.label_count,
        .exit_id = plan.label_count + 1,
        .next_label = plan.label_count + 2,
        .task_ty = task_ty_opt,
        .site_of = &site_of,
        .block_slot = &block_slot,
        .station_slot = &station_slot,
        .marker_target = &marker_target,
        .dropped_store = &dropped_store,
        .body = z_main,
        .value_free_yields = &value_free_yields,
        .yield_slot = &yield_slot,
        .def_store = &def_store,
        .use_loads = &use_loads,
    };
    const emitted = try emitter.emitBody(0, null);
    z_main = emitter.body;
    if (!emitted) {
        log.debug("flat cfg decline step=body-walk", .{});
        return false;
    }
    // Twin tails: done carries the delivered result, exit hands control to the driver.
    try z_main.appendSlice(gpa, &.{
        try writer.appendZLabel(plan.label_count),
        try writer.appendRet(base_refs.done_ref),
        try writer.appendZLabel(plan.label_count + 1),
        try writer.appendRet(base_refs.yielded_ref),
    });
    // The body is complete here: check it before the pass commits, so a structural mistake
    // declines and falls back instead of reaching the backend as a broken module.
    if (!try flatCfgVerifyBody(sema, z_main.items, gpa)) return false;
    try writer.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(owner_nav)), frame_ty.toIntern()) catch {};
    }
    log.debug("flat cfg emit func={} bodies={} sites={}", .{
        @intFromEnum(func_index), plan.body_label.items.len, plan.sites.items.len,
    });
    return true;
}

/// Measurement probe: derive the plan for a comp function and report its size or its audit
/// failure. Rejected shapes are probed too, because the point is how far plan derivation
/// reaches. The probe only ever logs, so it cannot alter which shapes the pipeline admits.
fn flatCfgSpikePlanProbe(func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!void {
    var cfg_survey = CfgSurvey{};
    defer cfg_survey.deinit(sema.gpa);
    try cfg_survey.run(sema, func_index, airViewOf(sema).getMainBody());
    var plan = try flatCfgPlanBuild(sema, &cfg_survey);
    defer plan.deinit(sema.gpa);
    if (flatCfgPlanAudit(sema, &plan, &cfg_survey)) |reason| {
        log.debug("flat cfg spike func={} audit={s}", .{ @intFromEnum(func_index), reason });
        return;
    }
    log.debug("flat cfg spike func={} bodies={} sites={} labels={}", .{
        @intFromEnum(func_index), plan.body_label.items.len, plan.sites.items.len, plan.label_count,
    });
}
