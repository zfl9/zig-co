//! z coroutine runtime task header type (z-pass new architecture).
//!
//! `@Task()` is synthesized by Sema instantiating this file's `Task` generic per the
//! root `ztask_traits`. See `docs/sessions/2026-09-04-z-semantics-spec.md` section 2.
//! Single shape only: only `*@Task()` (erased); no value types, no variants.
//! root frame memory trails after `@Task()`: `@spawn` allocates `frame_off(f) + frame_size(f)`,
//! where `frame_off(f)` is `@sizeOf(@Task())` rounded up to the frame's alignment (the padding
//! keeps every frame slot naturally aligned). Both the offset and the allocation size are stored
//! in the head, so a task that outlives the scope that spawned it can still find its frame and
//! hand its bytes back.

/// Template from which the compiler synthesizes `@Task()`. All params instantiated by
/// Sema from `ztask_traits` (default void/struct{}):
/// * `UserData`: the `ztask_traits` body itself (empty struct when undeclared); it lands in the
///   head's `userdata` field and user code reads it back as `@task().userdata`
/// * `Result`: `ztask_traits.Result` (root result type; spawn target return check)
/// * `ResumeArg`: `ztask_traits.ResumeArg` (`@yield` return / `@resume` argument)
/// z-pass L2a: spawn allocation helper (Sema emits the call with the size and the alignment
/// as placeholders, the pass backfills both). Returns an error union (Sema emits the native
/// try owning the error road; the pass consumes only success values. Plan A: the pass must
/// never hand-make cross-type error returns (isNextRet/ret_ptr traps, see the spawn0
/// case); error lowering always belongs to Sema).
///
/// The alignment argument carries max(@alignOf(@Task()), @alignOf(frame)): one allocation
/// holds the task head and the frame trailing it, and the head is reached through a `*Task`
/// that claims the task's natural alignment, so `alloc(u8, n)` (a byte-alignment promise
/// only) is not enough. The address returned here is the allocation's own base, which keeps
/// `@ptrCast` on the task pointer a valid way to reach the bytes for reclamation, so a
/// freeing companion would have to pass the same alignment.
pub fn spawn_alloc(
    a: @import("mem.zig").Allocator,
    n: usize,
    align_bytes: usize,
) error{OutOfMemory}![]u8 {
    const mem = @import("mem.zig");
    const ptr = a.rawAlloc(n, mem.Alignment.fromByteUnits(align_bytes), @returnAddress()) orelse
        return error.OutOfMemory;
    return ptr[0..n];
}
/// z_fn FuncTypes return exactly this (Sema navigational reference, see
/// `Sema.getZActorRetTy`).
pub const ActorRet = enum {
    /// Suspended (after storing pc, bubbles up the chain; the caller stores its own pc on
    /// read and bubbles up).
    yielded,
    /// Done (result already written to the caller slot or `state.done`; the caller reads
    /// canceling to decide continue/bubble-up).
    done,
};

pub fn Task(
    comptime UserData: type,
    comptime Result: type,
    comptime ResumeArg: type,
) type {
    return struct {
        // The z pass addresses these head fields by *name*: it resolves each reserved field and
        // proves the resolved declaration index and the field's type against the layout constants
        // in `work/zig-src/src/z_lower.zig` (`TaskHead.resolve`). Renaming or reordering a field
        // here must be mirrored there; a mismatch fails lowering loudly instead of letting the
        // pass address whichever field took over the old index. Zig's automatic layout stays free
        // to place the fields (the pass never reads an offset: it measures the head and stores the
        // frame offset inside it), and `tests/task-head-layout.zig` pins the head's size and
        // alignment as a budget.
        /// User payload (field 0): the whole `ztask_traits` body, reachable from user code as
        /// `@task().userdata`, and the only head field user code may write -- the five below are
        /// reserved: the pass owns them, so a store to one is a compile error, while reads stay legal
        /// (`@task().canceling` is how an actor cooperates with cancelling). Carried inline rather
        /// than through a pointer, so one
        /// allocation holds the head, the payload and the frame. `@spawn` initializes it at the
        /// spawn site with the body's own default field values -- the value a literal of that type
        /// with no field named would hold -- so a field that declares no default is a compile error
        /// there. A zero sized body (including an undeclared `ztask_traits`, i.e. `void`) needs no
        /// store and gets none.
        userdata: UserData,
        /// Drive entry (z-pass reserved): erased address of the root actor. `@spawn`
        /// writes it and the drive synthesis (`@resume`/`@cancel`) loads it, so the task
        /// carries its own actor identity and a driver needs no spawn chain in scope (the
        /// data pointer does not name the actor). A hand-written task literal that misses it
        /// is a compile error of its own, since the field declares no default.
        entry: *const fn (*anyopaque, *anyopaque, ?*anyopaque) ActorRet,
        /// Frame offset (z-pass reserved): byte distance from the task pointer to
        /// the frame trailing it, already padded up to the frame's alignment. `@spawn` is
        /// the only writer -- it knows the frame type, hence the alignment that frame must
        /// start at -- while `@resume`/`@cancel` only ever hold the task pointer, and the
        /// task type is keyed by the actor signature rather than by its frame, so the
        /// offset cannot be derived there. Writing it once and reading it by value keeps a
        /// single definition of the layout and lets frame slots claim natural alignment.
        /// 32 bits: a frame whose offset does not fit is refused at the spawn site, which
        /// measures it during lowering, so the field costs no run-time check.
        frame_off: u32,
        /// Allocation size (z-pass reserved): the byte length of the one allocation
        /// that holds this head and the frame trailing it. `Allocator.free` takes the length
        /// (unlike C's `free`), and a task outlives the scope that spawned it, so the freeing
        /// side has no other way to learn it. It sits in the head rather than in a side table
        /// because the task pointer is the only handle a driver holds. Freeing also needs the
        /// allocation's alignment, which is `max(@alignOf(@Task()), @alignOf(frame))` and
        /// therefore not derivable from these two fields; a caller that frees passes the same
        /// alignment `@spawn` asked for.
        alloc_size: u32,
        /// Task state (z-pass reserved): `.yielded` and `.done` are what a driver observes, the
        /// other three are transient. `.done` carries the root result, so this union's size
        /// follows `Result` and the head grows with it.
        state: union(enum) {
            /// First drive (transient, invisible to the driver side; the spawn head is its only
            /// writer and it carries no payload, since a first drive has no continuation context).
            spawning,
            /// Suspended (visible to the driver side, `@resume`-able).
            yielded,
            /// resume injects arg (transient; the payload stays valid for the whole drive, and the
            /// call site rewrites the tag once the actor returns).
            resuming: ResumeArg,
            /// Terminal state, payload = root result (callee writes straight through the
            /// result pointer).
            done: Result,
            /// Terminal state (mutually exclusive with `.done`; cooperative cancel finale).
            canceled,
        },
        /// Hidden bit: cancel-request flag (cooperative; leaf senses via `@task().canceling`
        /// or resume_arg).
        canceling: bool,
    };
}
