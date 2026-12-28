//! Standard-library side of the z coroutine ABI; not a user library.
//!
//! Sema resolves the declarations here by name; the lowering pass resolves the task
//! head's reserved fields by name and checks their types. User code uses z primitives
//! and the methods on `@Task()`. Importing this module directly bypasses Sema's
//! validation and the published type slots.
//!
//! `@Task()` is the head type Sema builds by instantiating `Task(ZContext, Result, ResumeArg)`
//! from the validated main-module `ZContext` and the payload types it derived from that context.
//! The user handle is only `*@Task()`; there is no value form or variant. A task is one
//! allocation: task head followed by the root frame, with the head carrying the alignment
//! and byte length `Task.free` needs once the task settles to `.done` or `.canceled`. A
//! zcall callee's frame is inlined in the caller's `frame.child` slot, so the chain stays
//! in the same task allocation; the head at its base keeps the stable `@Task()` type.
//!
//! A drive runs synchronously on the driver's thread and stack; this module creates
//! no threads, takes no locks, and orders no drives, so concurrent drives of one task
//! are undefined behaviour. Successive drives may run on different threads.

const debug = @import("debug.zig");
const mem = @import("mem.zig");

/// Allocate the one task allocation. Sema emits this call with size and alignment as
/// placeholders; the pass fills in the size and alignment it derives from the head and
/// the root frame. Sema owns the error path around the call (an `OutOfMemory` surfaces
/// on `@spawn`'s error union), and the pass consumes only the success slice.
///
/// The head and its trailing frame share one allocation, so the alignment is
/// `max(@alignOf(@Task()), @alignOf(frame))`; a byte-alignment promise is not enough.
/// The returned slice starts at the allocation base: the task pointer addresses the
/// same bytes that `Task.free` hands back using the length and alignment in the head.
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

/// Return status of one lowered zfn call. A zcall chain passes it from each callee to
/// its caller; only the root drive settles `Task.state`. The variant order is part of
/// the ABI: Sema and the pass address the two tags by index.
pub const DriveStatus = enum {
    /// This call suspended at a yield: the caller stores its pc and returns `yielded`,
    /// so the status bubbles up the zcall chain to the root drive.
    yielded,
    /// This call reached the lowered zfn's return. A zcall caller consumes the child
    /// result and continues; at the root, the drive settles `.done` or `.canceled`
    /// according to `canceling`.
    done,
};

/// Context type used when the main module declares no `ZContext`. It declares no contract
/// names, so Sema's per-name fallback gives `void` for both payload types; with no
/// hooks, no constructor or terminal call runs.
pub const DefaultContext = struct {};

/// Task head template instantiated by Sema. `Context` is the validated main-module `ZContext`
/// (or `DefaultContext`); `ResultType` and `ResumeArgType` are the payload types Sema
/// derived from that context. The template declares no discovery rules: the head below
/// is the ABI, and the two type aliases publish the payloads for library-side checks.
/// Direct instantiation is compiler-side layout instrumentation; ordinary code names
/// the head only as `@Task()`.
pub fn Task(comptime Context: type, comptime ResultType: type, comptime ResumeArgType: type) type {
    return struct {
        /// Payload type of `.done`, derived from `ZContext.Result` (`void` when absent).
        /// Published so the application can check its declared result against the head.
        pub const Result = ResultType;
        /// Payload type of `.resuming`, derived from `ZContext.ResumeArg` (`void` when
        /// absent). Published so a library can check the resume value it injects against
        /// the type `@yield()` returns.
        pub const ResumeArg = ResumeArgType;

        // `TaskAbi.Head.resolve` in src/z_lowering/TaskAbi.zig checks these reserved field
        // names, order and types against `TaskAbi.Layout` and the AIR the pass writes;
        // renaming or reordering a field requires updating that table. Field placement is
        // Zig's: the pass derives the frame offset from `alloc_align` at each drive.

        /// Inlined main-module `ZContext` body (field 0), read as `@task().ctx`. The only head
        /// field user code may write; stores to the five below are rejected while reads
        /// stay legal, and `@task().canceling` observes a cancel request. `@spawn`
        /// initializes it before the first drive in one of two ways: `ZContext.init`
        /// receives `&task.ctx` plus the spawn site's extra arguments, or, with no `init`,
        /// the context type's field defaults apply (a field without one is a compile
        /// error; a zero-sized body needs no store). Unlike the resume payload, which
        /// each drive overwrites, this value lives from spawn to free.
        ctx: Context,
        /// Erased address of the lowered root zfn (reserved). `@spawn` writes it and the
        /// drive reads it, so the task carries its own identity. The source signature has
        /// four erased parameters (task, frame, result, params); a build with error tracing
        /// prepends one at the calling convention. Reading the field is allowed (for example,
        /// comparing function pointers); calling through it bypasses the drive state machine
        /// and the cancel guard, so it is undefined behaviour.
        entry: *const fn (*anyopaque, *anyopaque, ?*anyopaque, ?*const anyopaque) DriveStatus,
        /// Allocation alignment (reserved): `max(@alignOf(@Task()), @alignOf(frame))`.
        /// Only `@spawn` writes it (only it knows the frame); `@resume`/`@cancel` hold
        /// just the task pointer, so a drive derives the frame start as
        /// `alignForward(@sizeOf(@Task()), alloc_align)` instead of reading a stored
        /// offset. `Task.free` passes this alignment back to the allocator, bit for bit.
        /// A power of two in 16 bits tops out at 32768; `@spawn` refuses a frame that
        /// needs more rather than narrowing it.
        alloc_align: u16,
        /// Allocation size (reserved): byte length of the one allocation holding head
        /// and frame. `Allocator.free` takes the length, and a task can outlive its
        /// spawning scope, so the freeing side learns it only here -- the task pointer
        /// is the only handle a driver holds. `Task.free` passes it back bit for bit.
        /// 32 bits: `@spawn` refuses an allocation that does not fit (`frame-too-large`)
        /// instead of truncating it.
        alloc_size: u32,
        /// Task state (reserved): written by the spawn head and by drive call sites. A
        /// nested zcall returns `DriveStatus` to its caller and does not rewrite this
        /// field; only the root drive settles it. `.spawning` and `.resuming` are
        /// transient and last for one drive; `.yielded`, `.done` and `.canceled` are
        /// stable and driver-visible. `.done` carries the root result, so this union's
        /// size follows `Result`.
        state: union(enum) {
            /// First drive (transient, driver-invisible; the spawn head is its only writer,
            /// no payload: a first drive carries no continuation).
            spawning,
            /// Resume payload injected by `@resume`/`@cancel` (transient; valid for the
            /// whole drive, the call site rewrites the tag once the lowered zfn returns).
            resuming: ResumeArg,
            /// Suspended (driver-visible, `@resume`-able; the call site writes this tag
            /// when the lowered zfn returns `yielded`).
            yielded,
            /// Terminal: payload is the root result, written through the hidden result
            /// pointer supplied by the caller.
            done: Result,
            /// Terminal: cooperative cancel finale, mutually exclusive with `.done`.
            canceled,
        },
        /// Cancellation latch (reserved): `@cancel` sets it once, and a zfn senses it
        /// via `@task().canceling` or the resume value injected with the cancel drive.
        /// The cooperative cleanup itself lives in the lowered zfn, not in this head.
        canceling: bool,

        /// Recover the task whose head holds this context -- the inverse of `@task().ctx`.
        /// `@fieldParentPtr` uses the compiler's real offset for the `ctx` field rather
        /// than a hand-written constant; `@alignCast` restates the alignment every live
        /// task has. The `@constCast` is the documented `container_of` recovery: the
        /// argument must be the `ctx` field of a live task, which is mutable because
        /// `@spawn` allocated it. Recovering from any other context is undefined behaviour.
        pub fn from_ctx(ctx: *const Context) *@This() {
            return @alignCast(@fieldParentPtr("ctx", @constCast(ctx)));
        }

        /// Hand the task's one allocation back. Only a terminal task can be freed:
        /// freeing a suspended task would strand its continuation's frame. Safety builds
        /// assert the terminal state; optimized builds rely on the caller's pairing
        /// discipline, as they do for re-driving a terminal task. Length and alignment
        /// come from the head and are passed back bit for bit, as the allocator's slot
        /// math requires.
        pub fn free(task: *@This(), allocator: mem.Allocator) void {
            debug.assert(task.state == .done or task.state == .canceled);

            const raw_bytes: [*]u8 = @ptrCast(task);
            const bytes = raw_bytes[0..task.alloc_size];
            const alignment = mem.Alignment.fromByteUnits(task.alloc_align);
            allocator.rawFree(bytes, alignment, @returnAddress());
        }
    };
}
