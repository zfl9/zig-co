//! AIR view and body reader in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Value = @import("../Value.zig");
const FailureChannel = @import("./FailureChannel.zig");
const abortCompilation = FailureChannel.abortCompilation;

/// Build a read-only view over the live Sema tables for one wrapper call. Kept private so no
/// caller outside this file can bind a view across an append; the public queries below each
/// call it for a single read.
fn airOf(sema: *const Sema) Air {
    return .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
}

/// Live-fetch one instruction tag (single bounds point for the per-inst read).
pub fn tagOf(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Tag {
    return sema.air_instructions.items(.tag)[@intFromEnum(inst)];
}

/// Live-fetch one instruction tag's name for debug messages, from the same bounds point as
/// `tagOf`.
pub fn tagNameOf(sema: *const Sema, inst: Air.Inst.Index) []const u8 {
    return @tagName(tagOf(sema, inst));
}

/// Read a value ref's type from a transient live view. The view stays inside this call, so the
/// query is safe across appends like `tagOf`.
pub fn typeOf(sema: *const Sema, inst: Air.Inst.Ref) Type {
    return airOf(sema).typeOf(inst, &sema.pt.zcu.intern_pool);
}

/// Read an instruction index's type from a transient live view.
pub fn typeOfIndex(sema: *const Sema, inst: Air.Inst.Index) Type {
    return airOf(sema).typeOfIndex(inst, &sema.pt.zcu.intern_pool);
}

/// Resolve a value ref's compile-time value (or null when runtime-known) from a transient live
/// view.
pub fn valueOf(sema: *const Sema, inst: Air.Inst.Ref) !?Value {
    return airOf(sema).value(inst, sema.pt);
}

/// Read a null-terminated string from the live `air_extra` table.
pub fn stringSlice(sema: *const Sema, name: Air.NullTerminatedString) []const u8 {
    return name.toSlice(airOf(sema));
}

/// Decode one extra record header from the live table. The caller has already checked the window
/// with `windowFits`/`assertExtraWindowFits`; this only re-derives the live view.
pub fn extraData(
    sema: *const Sema,
    comptime T: type,
    index: usize,
) @TypeOf(Air.extraData(undefined, T, index)) {
    return airOf(sema).extraData(T, index);
}

/// Whether the instruction must always be lowered (`Air.mustLower`) under the live tables.
pub fn mustLower(sema: *const Sema, inst: Air.Inst.Index) bool {
    return airOf(sema).mustLower(inst, &sema.pt.zcu.intern_pool);
}

/// Check a window against a live table length without overflowing the addition.
///
/// The one bounds guard for `air_extra` windows: a payload range is arithmetic on the `u32` an
/// instruction names, and the addition that reaches its end is done in `usize` so a bad offset
/// cannot wrap into a valid-looking range in a safety-off build. `BodyTree.walkBody` audits the
/// bodies it registers with it, `headerOf` checks a payload header before it is decoded,
/// `assertExtraWindowFits` checks the trailing array a header length names, and
/// `InstView.childBodies` uses it for the same soft decode.
pub fn windowFits(total: usize, start: usize, len: usize) bool {
    return start <= total and len <= total - start;
}

/// The header word count of one extra payload, checked before the header is decoded. A header is
/// read before any `BodyRef` exists to guard it (that handle checks the members it borrows, not
/// the words they are found through), so this is where a payload whose offset runs past the live
/// table is caught instead of decoding the neighbouring bytes as a length. A mismatch is not a
/// program shape: Sema wrote the offset, so it means the two layers disagree about words, which
/// `abortCompilation` reports with the instruction that named it.
fn assertHeaderFits(
    sema: *const Sema,
    inst: Air.Inst.Index,
    offset: u32,
    words: usize,
) void {
    const live = sema.air_extra.items.len;
    if (!windowFits(live, offset, words))
        abortCompilation("payload header outside extra: inst={d} tag={s} off={d} words={d} live={d}", .{
            @intFromEnum(inst), tagNameOf(sema, inst), offset, words, live,
        });
}

/// Assert one window of extra words lies inside the live table. `headerOf` checks the fixed
/// prefix; this checks the trailing array a length in that prefix names (call arguments, a
/// spawn's init arguments, an asm Ref table, a shuffle mask). `windowFits` does the addition in
/// `usize`, so the window's end cannot wrap into a valid-looking range.
pub fn assertExtraWindowFits(sema: *const Sema, inst: Air.Inst.Index, start: usize, count: usize) void {
    const live = sema.air_extra.items.len;
    if (!windowFits(live, start, count))
        abortCompilation("payload window outside extra: inst={d} tag={s} start={d} count={d} live={d}", .{
            @intFromEnum(inst), tagNameOf(sema, inst), start, count, live,
        });
}

/// The word count one extra payload header occupies. `Air.SwitchBr` counts its two header words
/// here; the hint bags and case records behind them are sized by `InstView.switchPayloadFits`.
pub fn headerWordCount(comptime T: type) usize {
    return @typeInfo(T).@"struct".fields.len;
}

/// Decode one extra header, checked against the live table first. A caller with no downgrade to
/// spend uses this instead of `extraData`: a header past the table would decode the neighbouring
/// payload as a length, whose body then points anywhere. The return type is `Air.extraData`'s own
/// anonymous struct rather than a hand-written copy: Zig does not treat two structurally equal
/// anonymous structs as the same type.
pub fn headerOf(
    sema: *const Sema,
    comptime T: type,
    inst: Air.Inst.Index,
    payload: u32,
) @TypeOf(Air.extraData(undefined, T, payload)) {
    assertHeaderFits(sema, inst, payload, headerWordCount(T));
    return extraData(sema, T, payload);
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
///    length shrink in the pass is AirSnapshot.restore, i.e. rollback itself).
/// 2. No cross-rollback use: a handle must not outlive the lowering attempt that created it
///    (all handles are function-local; restore truncates the length, tripping the check).
/// Both violations fail loud in get, with runtime safety on or off.
///
/// Consumption rules (the whole point of the type - a native slice bakes in the base
/// pointer and dangles on the next growth, so):
/// bound_get. A get() result is never bound to a name; every consumption point calls get() itself,
///     re-deriving the base live. A bound slice is a future dangling read.
/// cursorless_loop. Iteration always goes through BodyCursor (per-iteration get inside next()); never a
///     for over a get() slice when the loop body can append to the same table - the for
///     captures its slice once, up front, and appends mid-loop corrupt it. Appends to the
///     *other* table never move this backing store (separate ArrayLists), so cross-table
///     loops stay exact either way.
/// live_rewrite. Loops that rewrite the iterated body itself snapshot to an owned buffer first (live
///     re-reads would observe partial writes); the handle stays valid, the copy detaches.
/// held_slice. Single-statement whole-slice consumption (owned copies, length checks) uses get()
///     directly: no statement intervenes, so no growth can land in between.
/// Handles cover sema-backed bodies only. Owned side buffers are stable by ownership; the gate
/// checks a named slab slice and a `for (list.items)` range input against same-list growth, so the
/// remaining hazard is an alias it cannot tie back to the list. Mixed-provenance iterations in
/// append-free functions stay raw slices by necessity.
pub const BodyRef = struct {
    sema: *const Sema, // borrow source: base re-derived live on every read (OperandWalker precedent)
    off: u32, // handle state; read through extraOffset
    len: u32, // handle state; read through length
    extra_len: usize, // air_extra length at creation; shrink-only movement means rollback

    pub fn get(self: BodyRef) []const Air.Inst.Index {
        const items = self.sema.air_extra.items;
        const end: usize = @as(usize, self.off) + self.len;
        if (end > items.len or items.len < self.extra_len)
            abortCompilation("stale body handle (off={d} len={d} taken={d} live={d})", .{
                self.off, self.len, self.extra_len, items.len,
            });
        return @ptrCast(items[self.off..][0..self.len]);
    }

    /// Number of `Air.Inst.Index` words this handle spans.
    pub fn length(self: BodyRef) u32 {
        return self.len;
    }

    /// Offset in `air_extra` where this handle's window starts.
    pub fn extraOffset(self: BodyRef) u32 {
        return self.off;
    }

    /// Whole-body iteration cursor (validates the handle eagerly, so a bad handle fails at
    /// the loop head, never mid-loop).
    pub fn cursor(self: BodyRef) BodyCursor {
        return self.range(0, self.len);
    }

    /// Sub-range iteration cursor [lo, hi); bounds checked eagerly against the live body.
    pub fn range(self: BodyRef, lo: usize, hi: usize) BodyCursor {
        const live_len = self.get().len;
        if (hi > live_len or lo > hi)
            abortCompilation("body cursor range [{d},{d}) over len {d}", .{ lo, hi, live_len });
        return .{ .body = self, .pos = @intCast(lo), .end = @intCast(hi) };
    }
};

/// Offset-based iteration cursor: the loop form of BodyRef (see cursorless_loop). Each next() re-derives
/// the base from the live tables, so appends inside the loop body - to either table - cannot
/// corrupt the iteration. The cursor itself is pure offsets (no heap, no lifetimes); sema
/// threads explicitly per call. pos reads the upcoming index (last yielded = pos - 1), so
/// enumerate-style loops need no separate counter.
pub const BodyCursor = struct {
    body: BodyRef,
    /// Next member to read. Callers never inspect the counter directly: `memberIndex()` names the
    /// member just yielded, and `remaining()` covers the unread tail.
    pos: u32,
    end: u32,

    pub fn next(self: *BodyCursor) ?Air.Inst.Index {
        if (self.pos >= self.end) return null;
        const member = self.body.get()[self.pos];
        self.pos += 1;
        return member;
    }

    /// Index of the member most recently returned by `next()`.
    pub fn memberIndex(self: BodyCursor) u32 {
        if (self.pos == 0) abortCompilation("cursor member index requested before next()", .{});
        return self.pos - 1;
    }

    /// Cursor over the members this cursor has not yielded yet.
    pub fn remaining(self: BodyCursor) BodyCursor {
        return .{ .body = self.body, .pos = self.pos, .end = self.end };
    }
};

/// Borrow a body as an offset handle (see BodyRef). end/len are values, immune to realloc.
pub fn borrowBody(sema: *const Sema, end: usize, len: u32) BodyRef {
    if (end > std.math.maxInt(u32))
        abortCompilation("body offset outside u32 range: end={d}", .{end});
    return .{ .sema = sema, .off = @intCast(end), .len = len, .extra_len = sema.air_extra.items.len };
}

/// The function body as an offset handle, checked against the live table first. The main body has
/// no instruction to name it: the reserved `main_block` word holds the `Air.Block` payload offset.
/// An absent or out-of-range header is the same layer disagreement as a container header, so it
/// aborts here instead of letting `Air.getMainBody` slice from it.
pub fn mainBodyRef(sema: *const Sema) BodyRef {
    const air = airOf(sema);
    const items = air.extra.items;
    const header_index = @intFromEnum(Air.ExtraIndex.main_block);
    if (header_index >= items.len)
        abortCompilation("main block header absent: live={d}", .{items.len});
    const payload = items[header_index];
    if (!windowFits(items.len, payload, headerWordCount(Air.Block)))
        abortCompilation("main block payload outside extra: off={d} live={d}", .{ payload, items.len });
    const block = air.extraData(Air.Block, payload);
    if (!windowFits(items.len, block.end, block.data.body_len))
        abortCompilation("main body outside extra: off={d} len={d} live={d}", .{
            block.end, block.data.body_len, items.len,
        });
    return borrowBody(sema, block.end, block.data.body_len);
}
