# Recovering `*@Task()` from `*Context`: offset, alignment, and the head allocation

Date: 2026-10-27
Status: explanation, plus one `std.ztask` contract proposal and one test proposal. No compiler
behavior is proposed to change.
Scope: user-side pointer recovery across the synthesized task head's `ctx` field, and the
spawn/drive/free allocation facts carried by the same head.

## Summary

`@fieldParentPtr("ctx", &task.ctx)` does not compile when the context type's alignment is lower
than the task head's; the fix is one `@alignCast`. This is not a defect in the fork:

* `@fieldParentPtr` returns `*Parent`, so the result carries the parent's natural alignment, while
  the input only promises the field's natural alignment. Whenever
  `@alignOf(Parent) > @alignOf(Field)` the builtin cannot prove the result and rejects the
  expression. That is typed-pointer semantics, independent of this repository.
* The cast is sound for any live task: `@fieldParentPtr` subtracts the real comptime offset, and
  every live `*@Task()` satisfies `@alignOf(@Task())` by Zig's object model. It does not need the
  spawn allocation contract.
* The head's `ctx` field is **not** at offset 0 (auto layout reorders), so `@ptrCast` is the
  dangerous spelling: wrapped in `@alignCast` it compiles and yields a pointer into the middle of
  the head.

Everything below is measured on this tree (x86_64-linux, stage3 built in Debug; the probe was also
run with `-OReleaseSafe` and `-OReleaseFast`).

## Symptom and minimal reproduction

```zig
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
    refs: u32 = 7, // alignment 4: the context has no 8-aligned field
};

const Ctx = @TypeOf(@as(@Task(), undefined).ctx);

fn taskOf(ctx: *Ctx) *@Task() {
    return @alignCast(@fieldParentPtr("ctx", ctx));
}
```

Without the `@alignCast`:

```
error: @fieldParentPtr increases pointer alignment
note: '*ZTaskContext' has alignment '4'
note: '*ztask.Task(...)' has alignment '8'
note: use @alignCast to assert pointer alignment
```

The same helper compiles unchanged when the context contains a pointer, a `u64`, a `u128` or a
vector (alignment 8 or more). That is why the existing refcount test
(`tests/task-ctx-refcount.zig`, whose context holds an `Allocator`) never meets this error: its
context already reaches the head's alignment.

## Why the head's alignment can exceed the context's

The head has to hold `entry`, an erased function pointer, plus the `state` union whose payload is
the task result and the resume argument. On x86_64 a pointer is 8 bytes, so `@alignOf(@Task())` is
at least 8 no matter how small the context is. The fork cannot remove the gap:

* Moving `ctx` within the head does not change `@alignOf(Context)`: the alignment belongs to the
  context type, not to the field's position.
* Zig has no field-level `align` attribute on struct declarations.
* Making the head `extern` or `packed` would freeze the layout the head contract deliberately
  leaves to auto layout (and packed structs have no field addresses, which the pass requires for
  every head field).
* Lowering the head's alignment is not possible while it stores a function pointer and a state
  union that may carry wider payloads.

So `alignOf(Task) > alignOf(Context)` is forced exactly when the context has no 8-aligned field.
On a 32-bit target the same rule holds with that target's pointer alignment.

## Measured head shapes

`Result = u32`, `ResumeArg = struct { fd: i32, ev: u32 }`, context varied:

| context fields | ctx size/align | Task size/align | ctx offset | cast needed |
|---|---|---|---|---|
| none | 0 / 1 | 32 / 8 | 28 | yes |
| `u8` | 1 / 1 | 32 / 8 | 28 | yes |
| `u16` | 2 / 2 | 32 / 8 | 28 | yes |
| `u32` | 4 / 4 | 40 / 8 | 8 | yes |
| two `u32` | 8 / 4 | 40 / 8 | 8 | yes |
| `u64` | 8 / 8 | 40 / 8 | 0 | no |
| `u128` | 16 / 16 | 48 / 16 | 0 | no |
| pointer | 8 / 8 | 40 / 8 | 0 | no |
| `@Vector(4, f32)` | 16 / 16 | 48 / 16 | 0 | no |

Two facts fall out of the table:

* The cast is needed exactly when `@alignOf(Context) < @alignOf(@Task())`. With a small TCB
  (`u32` refcount and flags is the typical case) that is always.
* `@offsetOf(@Task(), "ctx")` is 0, 8 or 28 depending on the context's alignment, and it also
  changes with `Result`/`ResumeArg` (an empty context measured 24 under `Result = u32`,
  `ResumeArg = struct {}`, versus 28 under the `ResumeArg` in the table). Auto layout orders fields by
  alignment rather than declaration order: a
  plain `struct { a: u8, b: u64, c: u32 }` puts `b` at 0, `c` at 8 and `a` at 12 on the same build.
  Declaration index is not byte offset, which is exactly the warning the head contract makes; the
  pass itself only ever uses field indices (`TaskHead.resolve` proves name, index and type, and the
  layout constants are indices), never head offsets.

## Why the cast is sound

1. `@fieldParentPtr("ctx", p)` evaluates to `p - @offsetOf(Task, "ctx")`, a comptime constant, so
   the result is the task object that owns the context field, independent of where auto layout put
   it.
2. The precondition of the builtin is that `p` really is that task's `ctx` field. Given that, the
   result is a live `*Task`-typed object; Zig's object model guarantees every object of type `T` is
   aligned to `@alignOf(T)`.
3. Therefore the promise `@alignCast` restates is true. Safe builds insert the pointer-alignment
   check and it passes; `ReleaseFast` emits no check.

The spawn allocation independently gives the base the stronger alignment
`A = max(@alignOf(@Task()), @alignOf(frame))`, but the cast does not depend on it. The only way to
break the cast is to call the helper on a context pointer that is not a task's `ctx` field, which
is the same precondition `@fieldParentPtr` already documents. A fabricated head literal is not an
escape hatch either: a field-named `@Task()` literal that sets a reserved field is rejected by the
head write guard (measured with `.entry = undefined`).

Measured: the helper returns the exact task pointer for contexts of alignment 1, 2, 4, 8, 16 and
for the zero-sized context, in Debug, ReleaseSafe and ReleaseFast.

## The two wrong spellings

* `@fieldParentPtr("ctx", p)` without a cast: rejected at compile time (the symptom above).
* `@alignCast(@ptrCast(p))`: compiles and is **wrong**, because the offset is not zero. Under the
  head shape in the table, a `u32`-only context yields `task + 8` and a `u8` context yields
  `task + 28`. Any field read through it lands in the wrong bytes. `@ptrCast` alone cannot even
  reach this state (it also refuses to increase alignment), but the `@alignCast` wrapper silences
  the type checker.

Keep the two steps together in one helper so the second spelling has no place to appear.

## Options

**A. Cast at each call site (status quo).** Correct, but every call site has to remember the
`@alignCast`, and the nearby `@ptrCast` spelling looks equivalent.

**B. Add `Task.fromCtx` to `lib/std/ztask.zig` (recommended).** Three lines plus a comment, no ABI
or field change:

```zig
/// Recover the task that owns this context (the inverse of `@task().ctx`).
/// `@fieldParentPtr` subtracts the real comptime offset; `@alignCast` restates
/// the parent's alignment, which every live task already satisfies.
pub fn fromCtx(ctx: *Context) *@This() {
    return @alignCast(@fieldParentPtr("ctx", ctx));
}
```

It is reachable from any function as `@Task().fromCtx(ptr)` without naming the instantiation
(measured: method syntax on the type expression works, the same shape as `@Task().free(t, gpa)`).
One reviewed copy of the cast, one place documenting the precondition, and the `@ptrCast` variant
has no reason to appear. `TaskHead.resolve` is unaffected (it proves field name, index and type,
and extra methods do not change either).

**C. Store `*@Task()` in the context during `init`.** Zero casts afterwards, at the cost of one
pointer per task:

```zig
pub fn init(self: *@This(), allocator: std.mem.Allocator) void {
    self.allocator = allocator;
    self.owner = @alignCast(@fieldParentPtr("ctx", self));
}
```

This is the right choice when the runtime needs the task on every timer or waiter callback, and it
also gives the callback a task pointer without a second comptime offset. It does not remove the
cast, it moves it to one place per task type.

**D. Pass `*@Task()` to callbacks instead of `*Context`.** Free, because `@spawn`, the drive
sequence and `on_finish` all hold the task pointer. It only widens the callback signature.

Non-options are listed under "Why the head's alignment can exceed the context's". A compiler
builtin that maps `*Context` to `*@Task()` would also work (the compiler synthesized both types),
but a three-line std helper buys the same thing without a new language surface.

## Head allocation: who stores what and who reads it

One allocation holds the head and the frame; the base is the task pointer:

```
S  = @sizeOf(@Task())                                   compile-time, one head type per compilation
A  = max(@alignOf(@Task()), @alignOf(frame))            per actor, measured by the spawn lowering
F  = alignForward(S, A) = ((S - 1) | (A - 1)) + 1       A is a power of two (alignment invariant)
size = F + frame_size
@spawn: base = rawAlloc(size, A)                        base is A-aligned, task == base
drive:  frame = base + F, both from S and the stored A
free:   rawFree(base[0..alloc_size], A)
```

| head field | written by | read by | why it is stored |
|---|---|---|---|
| `ctx` | spawn (default value, or the `init` call on `&task.ctx`) | user via `@task().ctx` | the per-task payload; the only user-writable head field |
| `entry` | spawn | drive (load, then the indirect actor call) | the erased actor address is the task's identity |
| `alloc_align` (`A`) | spawn | drive (derive `F`), `Task.free` | one head type per compilation, frames per actor: a driver holding only `*@Task()` cannot name the frame, so `A` is not derivable |
| `alloc_size` | spawn | `Task.free` | `rawFree` takes a length, and nothing else in the head can derive it |
| `state` | spawn (`.spawning`), the drive site, the actor (the result payload) | user `switch`, the drive guard, `on_finish` | driver protocol and terminal detection |
| `canceling` | spawn (`false`), `@cancel` | the leaf via `@task().canceling`, the per-`z_call`-site guard | cooperative cancel request |

The one asymmetry worth restating is `alloc_size`: only `free` reads it. Drive reads
`alloc_align` and nothing else from the allocation block; `frame_size` is never stored (the
actor's own type knows it), and `F` is never stored (it is a function of the compile-time `S` and
the stored `A`). That is why the head carries an alignment rather than a frame offset: the offset
is derivable, the alignment is not, and a stored offset would be a second definition of the same
layout.

Consequences pinned by tests:

* `alloc_size > u32` has no representation: the spawn lowering refuses the shape as a clean
  decline (`frame-too-large`), it never truncates.
* `A` fits `u32` trivially; the drive widens it to pointer width once before the byte arithmetic.
* `rawFree` must receive the same length and alignment that `rawAlloc` was given bit for bit (a
  general-purpose allocator computes its slot index from both), which is the reason both fields
  exist and why `Task.free` passes them back unchanged.
* Spawn uses `std.mem.alignForward`, the drive uses the or-shape; the two are equal because `A` is
  a power of two, which Zig's `Alignment` type guarantees.

Measured with the counting allocator in `tests/spawn-align-request.zig` (vector-parameter frame,
empty context, `Result = void`): one allocation, `head = 24`, `task_align = 8`, `frame_align = 16`,
`A = 16`, `F = 32`, `alloc_size = 80`, and the frame slot lands on its natural alignment. The same
test asserts the stored `A` equals what the allocator was asked for, the base is aligned to it, and
`alloc_size` equals the requested length. `tests/frame-align-hostile-alloc.zig` pins the case where
a fixed-buffer allocator is pushed off the grid: the request must cover the frame's alignment, not
the head's. `tests/task-head-layout.zig` pins the head's size and alignment budget, and
`tests/task-alloc-count.zig` pins one allocation plus one free per task.

The `state` union is head-resident, so `Result` and `ResumeArg` are per-task costs, not per-drive
costs: a 64-byte resume argument or result grows every head by 64 bytes (measured: `task = 32` with
`Result = u32`, `ResumeArg = struct {}`; `task = 96` with either payload at 64 bytes; `task = 64`
with both at 32). A port that wants the C++ shape (the event context passed by pointer, the root
result ignored) should keep `ResumeArg` a small tag-plus-pointer pair instead of inlining the
event struct.

## Evidence

Reproduction and shape matrix (git-ignored scratch area, kept for this investigation):

* `work/tmp/ztask-port-probe/p-ctx-recover.zig` -- alignment 4 context, `@fieldParentPtr` +
  `@alignCast` versus `@ptrCast`, measured offset, Debug/ReleaseSafe/ReleaseFast.
* `work/tmp/ztask-port-probe/p-ctx-empty-parent.zig` -- zero-sized context.
* `work/tmp/ztask-port-probe/align/` -- the head-shape matrix generator and its outputs.
* `work/tmp/ztask-port-probe/recover/` -- the round-trip generator for contexts of alignment 1, 2,
  4, 8 and 16 (including pointer and vector contexts), run in Debug, ReleaseSafe and ReleaseFast.
* `work/tmp/ztask-port-probe/head-size/` -- the `Result`/`ResumeArg` payload matrix (task head sizes).
* `work/tmp/ztask-port-probe/p-zig-layout.zig` -- auto layout reorders fields (plain struct).
* `work/tmp/ztask-port-probe/p-align-facts.zig` -- field sizes, alignments and offsets.

Existing pins that cover the adjacent ground: `tests/spawn-align-request.zig`,
`tests/frame-align-hostile-alloc.zig`, `tests/task-head-layout.zig`, `tests/task-alloc-count.zig`,
`tests/task-ctx-refcount.zig` (context whose alignment already reaches the head's, so it does not
exercise the cast), and `tests/spawn-ctx-init-selfref.zig` (the `&task.ctx` self-reference route).

## Follow-ups

1. Add `Task.fromCtx` to `lib/std/ztask.zig` (option B). It is a user-facing helper, so it needs
   the usual full matrix after the edit; no pass change and no head change.
2. Add one permanent positive test for the alignment-4 context plus `@fieldParentPtr` recovery,
   asserted in safe builds (the pointer-alignment check is the witness). The corpus currently has
   only alignment-8 contexts, so this boundary is unpinned. Suggested name by symptom:
   `tests/task-ctx-recover-small-align.zig`.
3. If the runtime adopts option C (self pointer in `ctx`), record that choice next to the refcount
   pattern, because the two share the `init` hook and the same ask (a stable task pointer from a
   context-only callback).

**Closed out 2026-10-27**: items 1 and 2 landed. `Task.fromCtx` is option B exactly as scoped -- a
user-facing helper, no pass change, no head change -- and its full matrix ran because
`lib/std/ztask.zig` is a compiler contract (`12d94265`). The alignment-4 case exists under the
suggested name and asserts in safe builds (`243389a4`); it pins two routes rather than one, because
the hand-written cast and the helper turn out not to accept the same arguments: Zig rejects a
`@fieldParentPtr` that would discard const, so only the helper can take a read-only view of `ctx`.
That was not known when this list was written, and it is the stronger argument for the helper.

Item 3 stays conditional, and correctly so: the runtime library is not written yet, so there is no
"adopts option C" decision to record. When that work starts, the note belongs beside the refcount
pattern, as this item says.
