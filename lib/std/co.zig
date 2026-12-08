//! Compiler-facing ABI for the z dialect; not a user library.
//!
//! Every declaration here is an implementation anchor that Sema or the lowering pass
//! resolves by name: `Task`, `DefaultContext`, `DriveStatus` and `spawn_alloc` are
//! looked up in `std.co`, and the lowering pass checks the head fields against
//! `TaskHeadLayout`. User code reaches this machinery through the builtins
//! (`@Task()`, `@task()`, `@spawn()`, `@yield()`, `@resume()`, `@cancel()`) and
//! through the methods on the task type (`free`, `from_ctx`). Importing this module
//! or instantiating `Task` directly bypasses Sema's validation and the published
//! type slots; only compiler-side instruments may do that to measure layout.
//!
//! `@Task()` is built by Sema instantiating this file's `Task` generic per the
//! root `ZContext`.
//! Single shape only: only `*@Task()` (erased); no value types, no variants. The frame
//! trails the head in one allocation: `@spawn` allocates `alignForward(head_size,
//! alloc_align) + frame_size`, and the head carries the alignment and the length, so a
//! task that outlives its spawning scope can still free its own bytes (`Task.free`).
//! The task is that whole allocation (head plus root frame); `@Task()` names only the head type.
//! A zcall callee's frame is inlined into its caller's `child` slot and stays in the same task.
//!
//! A drive is synchronous: it runs on the driver's own thread and stack, and nothing here creates
//! a thread, takes a lock, or orders two drives, so driving one task concurrently is undefined
//! behaviour. Different drives of the same task may run on different threads; the runtime does not
//! require thread affinity. The thread context is sampled where an expression is evaluated -- a
//! call site's setup, a spawn point, a resume or cancel argument -- and that sampled value then
//! lives in task storage, so a later drive reads the value, not the thread it came from. A
//! `threadlocal` destination is the other side of that line: it is a place, so the drive that
//! performs the store derives its address, and the instance written is that drive's thread's.

const debug = @import("debug.zig");
const mem = @import("mem.zig");

/// Spawn allocation helper: Sema emits the call with the size and the alignment as
/// placeholders and the pass backfills both. Returns an error union; Sema emits the
/// native try owning the error path and the pass consumes only success values. The pass
/// never hand-makes cross-type error returns (error lowering belongs to Sema).
///
/// The alignment argument carries max(@alignOf(@Task()), @alignOf(frame)): one allocation
/// holds the head and the trailing frame, and the head is reached through a `*Task` that
/// claims the task's natural alignment, so a byte-alignment promise is not enough. The
/// address returned is the allocation base, so `@ptrCast` on the task pointer reaches the
/// bytes `Task.free` hands back; the head carries the alignment and the length it passes
/// back.
pub fn spawn_alloc(
    allocator: mem.Allocator,
    size: usize,
    alignment: usize,
) error{OutOfMemory}![]u8 {
    const base = allocator.rawAlloc(
        size,
        mem.Alignment.fromByteUnits(alignment),
        @returnAddress(),
    ) orelse return error.OutOfMemory;
    return base[0..size];
}

/// What one drive of a lowered zfn returns.
///
/// A zcall chain drives each callee's lowered zfn in turn, so this status is
/// per call, not the task's lifecycle state. A nested `yielded` is propagated
/// by the caller's zcall site; only the root drive turns that propagation into
/// `Task.state.yielded`. A nested `done` hands the child result back to its
/// caller, which continues; only the root drive settles the task's terminal
/// state.
pub const DriveStatus = enum {
    /// This call suspended at a yield. The caller stores its own pc and returns
    /// `yielded` as well, so the result bubbles up the zcall chain to the root
    /// drive.
    yielded,
    /// This call reached the lowered zfn's return. A zcall caller consumes the
    /// child result and continues; at the root, the drive settles the task
    /// state, where `canceling` selects `.done` or `.canceled`.
    done,
};

/// Root context used when the compilation declares no `ZContext`. Carrying the two
/// type declarations here lets the template read them unconditionally; Sema checks
/// user-declared contexts before instantiation.
///
/// Sema recognizes exactly four declaration names on the root `ZContext`: `Result` and
/// `ResumeArg` (types, each falling back per name to the matching declaration here) plus
/// `init` and `on_finish` (optional hooks). The contract is read from more than one file -- Sema
/// at each z site and this template inside the standard library -- so every declaration is either
/// `pub` or absent. Sema rejects a private one, even when the z site sits in the root file, rather
/// than letting one reader see it and the other fall back. This type declares no hooks on purpose:
/// without a user context there is no constructor call and no terminal call, while a context that
/// declares either hook is validated by Sema and consumed by lowering. Any other declaration name
/// is ordinary Zig and never activates dialect behavior.
pub const DefaultContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};

/// Template from which the compiler builds `@Task()`. Sema passes the `ZContext`
/// body, or `DefaultContext` when the root declares none. `Result` and `ResumeArg`
/// are optional declarations of that context: each one falls back on its own, so a
/// context may declare either, both, or neither. Sema rejects a non-public declaration
/// before this template is instantiated, so the `@hasDecl` fallback here answers an
/// absent name only.
pub fn Task(comptime Context: type) type {
    const Result = if (@hasDecl(Context, "Result")) Context.Result else DefaultContext.Result;
    const ResumeArg = if (@hasDecl(Context, "ResumeArg")) Context.ResumeArg else DefaultContext.ResumeArg;

    return struct {
        // The z lowering pass addresses these head fields by *name*: it resolves each reserved field
        // and proves the resolved declaration index and the field's type against the layout constants
        // in `src/z_lowering/TaskHead.zig` (`TaskHeadLayout`, checked by `TaskHead.resolve`).
        // Renaming or reordering a field here must be mirrored there; a mismatch fails lowering
        // loudly instead of letting the pass address whichever field took over the old index. Zig's
        // automatic layout stays free to place the fields (the pass never reads an offset: it
        // measures the head and stores the frame offset inside it), and `tests/task-head-layout.zig`
        // pins the head's size and alignment as a budget.

        /// Task-lifetime user context (field 0): the whole `ZContext` body, read back
        /// as `@task().ctx`. The only head field user code may write; the five below are
        /// z-dialect reserved (a store to one is a compile error, reads stay legal:
        /// `@task().canceling` is how a zfn observes a cancel request). Not the per-resume
        /// event context -- that is `ResumeArg`, fresh on every drive; this one lives as
        /// long as the task, spawn to free, carried inline so one allocation holds head,
        /// payload, and frame. `@spawn` initializes it from the body's default field
        /// values, so a field without a default is a compile error there; a zero-sized
        /// body needs no store and gets none.
        ctx: Context,
        /// Drive entry (z-dialect reserved): erased address of the lowered zfn that implements
        /// the root zfn. `@spawn` writes it, the drive build loads it, so the task carries its own
        /// identity and a driver needs no spawn chain in scope. A hand-written literal missing it
        /// is a compile error of its own (no default declared). The source signature is always the
        /// three erased parameters below; a build with error tracing prepends a trace pointer at
        /// the machine calling convention, so the emitted form can have four. The field is readable
        /// for observation (for example, comparing function pointers), but calling through it is
        /// not a supported user channel: it bypasses the drive state machine, the resume protocol
        /// and the cancel guard, which is undefined behaviour.
        entry: *const fn (*anyopaque, *anyopaque, ?*anyopaque) DriveStatus,
        /// Allocation alignment (z-dialect reserved): `max(@alignOf(@Task()), @alignOf(frame))`.
        /// Only `@spawn` writes it (only it knows the frame); `@resume`/`@cancel` hold just
        /// the task pointer, keyed by zfn signature rather than frame, so the alignment
        /// cannot be rederived there. The frame offset is
        /// `alignForward(@sizeOf(@Task()), alloc_align)`; `Task.free` passes this same value
        /// back to the allocator, bit for bit.
        /// 16 bits: the value is a power of two, so 32768 is the largest alignment it can hold;
        /// `@spawn` refuses a frame that needs more (a compile error, not a run-time trap).
        alloc_align: u16,
        /// Allocation size (z-dialect reserved): byte length of the one allocation holding head
        /// and frame. `Allocator.free` takes the length (unlike C's `free`), and a task
        /// outlives its spawning scope, so the freeing side learns it only here -- the task
        /// pointer is the only handle a driver holds. The allocation alignment rides along
        /// in `alloc_align` (not derivable from the size alone).
        /// 32 bits: the spawn lowering refuses an allocation of 4 GiB or more (`FrameTooLarge`)
        /// rather than narrowing it, so no per-task frame comes near that.
        alloc_size: u32,
        /// Task state (z-dialect reserved): the aggregate at the task root. A nested zcall
        /// returns `DriveStatus` to its caller and does not rewrite this field; only the root
        /// drive settles it. The `*-ing` variants are transient drive states; the `*-ed` variants
        /// are stable and driver-visible. `.done` carries the root result, so this union's size
        /// follows `Result`.
        state: union(enum) {
            /// First drive (transient, driver-invisible; the spawn head is its only writer,
            /// no payload: a first drive carries no continuation).
            spawning,
            /// Resume arg injected (transient; valid for the whole drive, the call site
            /// rewrites the tag once the lowered zfn returns).
            resuming: ResumeArg,
            /// Suspended (driver-visible, `@resume`-able).
            yielded,
            /// Terminal: payload is the root result (callee writes through the result pointer).
            done: Result,
            /// Terminal: cooperative cancel finale (mutually exclusive with `.done`).
            canceled,
        },
        /// Cancel-request flag (cooperative; the leaf senses it via `@task().canceling`
        /// or the resume arg).
        canceling: bool,

        /// Recover the task whose head holds this context -- the inverse of `@task().ctx`.
        /// `@fieldParentPtr` subtracts the real comptime offset, so this tracks the field order
        /// automatically; `@ptrCast` would not, because `ctx` does not sit at offset 0 -- the head
        /// fields that precede it grow with `Result`. `@alignCast` restates the head's alignment,
        /// which every live task satisfies.
        ///
        /// The const is discarded on purpose, the way C's `container_of` does: the argument must be
        /// the `ctx` field of a live task, and such a value is always mutable -- `@spawn`
        /// allocated it, the context `init` writes it, and user code may write it. A
        /// `*const Context` is the caller's read-only view, not an immutable object. Recovering
        /// from any other context -- a standalone copy, or one whose task was already freed -- is
        /// undefined behaviour.
        pub fn from_ctx(ctx: *const Context) *@This() {
            return @alignCast(@fieldParentPtr("ctx", @constCast(ctx)));
        }

        /// Hand the task's one allocation back. Only a terminal task can be freed: freeing
        /// a suspended task would strand its continuation's frame, so safety builds refuse
        /// and optimized builds treat it as a pairing violation (same rule as re-driving a
        /// terminal task). Length and alignment come from the head and are passed back bit
        /// for bit, as the allocator's slot math requires.
        pub fn free(task: *@This(), allocator: mem.Allocator) void {
            debug.assert(task.state == .done or task.state == .canceled);

            const raw_bytes: [*]u8 = @ptrCast(task);
            const bytes = raw_bytes[0..task.alloc_size];
            const alignment = mem.Alignment.fromByteUnits(task.alloc_align);
            allocator.rawFree(bytes, alignment, @returnAddress());
        }
    };
}
