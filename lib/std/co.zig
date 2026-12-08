//! Standard-library side of the z coroutine ABI; not a user library.
//!
//! Sema resolves the declarations here by name; the lowering pass resolves the task
//! head's reserved fields by name. User code uses z primitives and the methods on
//! `@Task()`. Importing this module directly bypasses Sema's validation and the
//! published type slots.
//!
//! `@Task()` is the head type Sema builds by instantiating
//! `Task(ZContext, Result, ResumeArg)` from the validated root context and the two
//! types it derived from that context. The user handle is only `*@Task()`; there is no value
//! form or variant. A task is one allocation: task head followed by the root frame,
//! with the head carrying the alignment and byte length `Task.free` needs once the
//! task settles to `.done` or `.canceled`. A zcall callee's child frame is inlined
//! in the caller's `child` frame slot, so the chain stays in the same task allocation;
//! the head at its base keeps the stable `@Task()` type.
//!
//! A drive runs synchronously on the driver's thread and stack; this module creates
//! no threads, takes no locks, and orders no drives, so concurrent drives of one task
//! are undefined behaviour. Drives of one task may run on different threads. The
//! execution context is sampled at the evaluation point and stored in the task; later
//! drives read the stored value. A `threadlocal` destination is a place, so the drive
//! that stores it derives its address on that drive's thread.

const debug = @import("debug.zig");
const mem = @import("mem.zig");

/// Sema emits this call with size and alignment as placeholders; the pass backfills
/// them. The returned error union belongs to Sema's `try`, and the pass consumes only
/// the success value.
///
/// The allocation holds the task head and its trailing frame, so the alignment is
/// `max(@alignOf(@Task()), @alignOf(frame))`; a byte-alignment promise is not enough.
/// The result is the allocation base: the task pointer reaches the same bytes that
/// `Task.free` hands back using the head's stored length and alignment.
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

/// Return status from one lowered zfn call. A zcall chain drives each callee in turn,
/// so each call returns its own status; only the root drive settles `Task.state`.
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

/// Context type used when the root declares no `ZContext`. It declares neither
/// `Result` nor `ResumeArg`, so Sema's per-name derivation falls back to `void` for
/// both and the head carries no result or resume payload.
///
/// Sema recognizes exactly four root names: `Result`, `ResumeArg`, `init`, `on_finish`.
/// This type declares no hooks, so no constructor or terminal call runs. Other names
/// are ordinary Zig and do not activate dialect behavior.
pub const DefaultContext = struct {};

/// Template Sema instantiates to build `@Task()`: the validated root context type
/// (or `DefaultContext` when the root declares none) and the two types Sema derived
/// from that context's declarations. The template reads no declarations from
/// `Context`; it stores both types as `Result` and `ResumeArg` and uses them for the
/// head's state payloads. Direct calls are compiler-side layout instrumentation;
/// user code names the result through `@Task()`.
pub fn Task(comptime Context: type, comptime ResultType: type, comptime ResumeArgType: type) type {
    return struct {
        /// The root result type the compiler derived from `ZContext.Result` (`void`
        /// when the context declares none). `.done` carries a value of this type, so
        /// library code reads `@Task().Result` to check its callback result against
        /// the type the task head stores.
        pub const Result = ResultType;
        /// The resume-argument type the compiler derived from `ZContext.ResumeArg`
        /// (`void` when the context declares none). `.resuming` carries a value of
        /// this type, so library code reads `@Task().ResumeArg` to check the type its
        /// callback receives from `@yield()`.
        pub const ResumeArg = ResumeArgType;

        // The lowering pass resolves reserved head fields by name and checks their types
        // against `TaskHeadLayout` in `src/z_lowering/TaskHead.zig`; rename or reorder
        // requires updating that table. Layout stays Zig's choice: the pass measures the
        // head and stores the frame offset in it, while `tests/task-head-layout.zig` pins
        // the head's size and alignment.

        /// Inlined root `ZContext` body (field 0), read as `@task().ctx`. The only head
        /// field user code may write; the five below are reserved (reads legal, stores
        /// rejected), and `@task().canceling` observes a cancel request. Unlike `ResumeArg`,
        /// which is fresh per drive, this value lives from spawn to free. `@spawn` initializes
        /// it from field defaults; a field without one is a compile error there, and a
        /// zero-sized body needs no store.
        ctx: Context,
        /// Erased address of the lowered root zfn (reserved). `@spawn` writes it and the
        /// drive reads it, so the task carries its own identity. The source signature is
        /// three erased parameters; error tracing may prepend one at the machine calling
        /// convention. Reading the field is allowed (for example, comparing function
        /// pointers); calling through it bypasses the drive state machine and the cancel
        /// guard, so it is undefined behaviour.
        entry: *const fn (*anyopaque, *anyopaque, ?*anyopaque) DriveStatus,
        /// Allocation alignment (reserved by the z coroutine ABI):
        /// `max(@alignOf(@Task()), @alignOf(frame))`.
        /// Only `@spawn` writes it (only it knows the frame); `@resume`/`@cancel` hold just
        /// the task pointer, keyed by zfn signature rather than frame, so the alignment
        /// cannot be rederived there. The frame offset is
        /// `alignForward(@sizeOf(@Task()), alloc_align)`; `Task.free` passes this same value
        /// back to the allocator, bit for bit.
        /// 16 bits: the value is a power of two, so 32768 is the largest alignment it can hold;
        /// `@spawn` refuses a frame that needs more (a compile error, not a run-time trap).
        alloc_align: u16,
        /// Allocation size (reserved by the z coroutine ABI): byte length of the one
        /// allocation holding head and frame. `Allocator.free` takes the length (unlike C's
        /// `free`), and a task outlives its spawning scope, so the freeing side learns it
        /// only here -- the task pointer is the only handle a driver holds. The allocation
        /// alignment rides along in `alloc_align` (not derivable from the size alone).
        /// 32 bits: the spawn lowering refuses an allocation of 4 GiB or more (`FrameTooLarge`)
        /// rather than narrowing it, so no per-task frame comes near that.
        alloc_size: u32,
        /// Task state (reserved by the z coroutine ABI): the aggregate at the task root.
        /// A nested zcall returns `DriveStatus` to its caller and does not rewrite this field;
        /// only the root drive settles it. The `*-ing` variants are transient drive states;
        /// the `*-ed` variants are stable and driver-visible. `.done` carries the root result,
        /// so this union's size follows `Result`.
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
        /// `@fieldParentPtr` uses the real comptime offset (`ctx` is not at offset 0);
        /// `@alignCast` restates the alignment every live task has. The `@constCast` is
        /// the documented `container_of` recovery: the argument must be the `ctx` field
        /// of a live task, which is mutable because `@spawn` allocated it. Recovering
        /// from any other context is undefined behaviour.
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
