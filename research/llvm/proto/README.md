# LLVM IR Coroutine Prototype Validation Report

> Date: 2026-08-13
> Toolchain: system LLVM 22.1.8 (opt/llc/lli)
> Target integration version: zig 0.15.2 (bundled LLVM 20.1.2)
> Goal: add suspend fn to Zig (multiple suspend/resume, zero dynamic allocation, no yield generator)

## Summary

| Validation item | Result | File |
|---|---|---|
| Caller-provided storage = deterministic zero heap allocation | ✅ assembly confirms 0 malloc/free | `01-basic.ll` |
| Compile-time frame size/alignment read-back (coro.size -> constant) | ✅ size=24, align=8 | `02-frame-size.ll` |
| Multiple suspend points + spill across suspends + coro.save separation | ✅ | `03-multi-suspend.ll` |
| Await parent/child frames + final suspend + coro.done + cascading destroy | ✅ | `04-await.ll` |
| Await awaiter chain (waiter registration + cascading wakeup on completion, Zig 0.9 model) | ✅ | `05-waiter.ll` |
| Child frame as a parent coroutine local var automatically nested in the parent frame (frame chain = logical stack) | ✅ | `06-nested.ll` |
| Index switch folds to direct branches at O2 | ✅ (zero indirect calls after inlining) | `01-basic.O2.ll` |

**Main conclusion: with the switched-resume ABI and frontend-provided frame storage, a suspend fn
with zero dynamic allocation, multiple suspend/resume points, and destruction can be implemented on
pure LLVM infrastructure. C++20's "mandatory malloc + magical HALO" comes entirely from its language
specification, not from an LLVM limitation.**

## Experiment 01: zero-allocation basic model

Corresponding Zig semantics:

```zig
suspend fn counter(start: i32, limit: i32) void {
    var i = start;
    while (i < limit) { log(i); suspend; i += 1; }
}
```

Key IR pattern (the code the future Zig LLVM backend should generate):

```llvm
; ramp signature: (ptr frame.storage, args...)
%id  = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
%hdl = call ptr @llvm.coro.begin(token %id, ptr %frame.storage)  ; <- no malloc
%sus = call i8 @llvm.coro.suspend(token none, i1 false)
switch i8 %sus, label %suspend.block [i8 0, label %resume; i8 1, label %destroy]
```

**Findings**:
1. In this experiment, the handle returned by `coro.begin` equals the passed storage (the docs warn
   it may be offset; reserve extra space according to alignment; Zig's @Frame layout needs slack).
2. In the "frontend never allocated" mode, `coro.free` **returns the storage pointer (non-null)**!
   Therefore the C++ documentation protocol "free only when free.mem != null" does not apply—the
   correct approach is for the Zig frontend not to emit a free call at all.
3. The destroy branch (case 1) correctly executes cleanup code that "simulates defers".
4. Destroy after completion is still legal and necessary.

## Experiment 02: frame size read-back (the core Zig comptime challenge)

`coro.size`/`coro.align` fold to constants after CoroSplit:

```llvm
define i64 @counter.frame.size() {
entry:
  store i64 8, ptr @counter.align, align 4   ; coro.align -> 8
  ret i64 24                                 ; coro.size -> 24
}
```

**Conclusion**: generate a "size function" -> run CoroSplit -> read back the constants; this makes
`@Frame(T)` a value type with a compile-time known size. That is Zig 0.10's route; it is verified
feasible at the IR level.

Frame layout example (LLVM builds it automatically; the frontend does not care):

```llvm
%counter.ramp.Frame = type { ptr, ptr, i32, i32, i1 }
;  resume fn | destroy fn | limit spill | i spill | suspend index
```

## Experiment 03: multiple suspend points + coro.save

- Multiple suspend points -> the frame stores a suspend index, and resume/destroy switch back
  (LLVM generates this automatically).
- Local variables live across a suspend point automatically spill into the frame (the frontend does
  nothing).
- `coro.save` and `coro.suspend` are separate: make the frame resumable first, then register the
  callback—this pattern is required for io_uring/epoll (the callback may trigger resume before suspend).

## Experiment 04: await parent/child frames

Corresponding Zig semantics:

```zig
suspend fn parent(max: i32, out: *i32) void {
    const h = child(max, out);                  // async call: run to first suspend point
    while (!h.done()) { resume h; suspend; }    // await
}
```

Verified:
- `async call` = call ramp (synchronously runs to the first suspend point), get a handle.
- `await` = loop resume + `coro.done` check (**the child coroutine needs a final suspend before
  coro.done can be used**—Zig codegen must inject final suspend automatically).
- Child frame handle lives across a parent suspend point -> automatically spilled into the parent
  frame (`%parent.ramp.Frame` contains a child.hdl slot).
- Destroying the parent frame -> destroying child frames in the parent cleanup = **cascading destroy**
  (the foundation of Zig frame lifetime semantics).

```llvm
%child.ramp.Frame  = type { ptr, ptr, ptr, i32, i32, i1 }  ; contains result.slot, i, max spill
%parent.ramp.Frame = type { ptr, ptr, ptr, i1 }            ; contains child.hdl spill
```

## Experiment 05: awaiter chain (the final semantic model for await)

The driver polling in 04 is a pull model (minimal verification primitive); **real await should use a
push model**:

```
parent await child:
  child.done() ? read result directly                     // fast path
  : child.awaiter = parent_hdl; parent.suspend()          // register waiter + suspend
child completion path (generated by frontend):
  run defers -> awaiter != null ? resume(awaiter) -> final suspend
event loop: callback fires -> resume(child)
```

Verified (`05-waiter.ll`); runtime output:

```
[child] produce i=0
[child] produce i=1
[child] produce i=2
[child] defers run        <- completion: defers -> wake waiter -> final suspend
[parent] woken result=2   <- parent woken by cascade, reads result
[parent] defers run
```

Key conclusions:
- **A completed child needs no destroy** (a benefit of value-type frames): its defers have already
  run, and the frame memory belongs to the owner (parent frame or caller stack). Destroy is only for
  "canceling a suspended frame".
- A child waking its waiter while "running" is legal; the waiter contract is to only read the result
  and not resume/destroy the child. Cost: nested calls (stack depth = chain depth); a flat stack
  requires musttail from the async ABI.
- The parent must use coro.save in the "register waiter -> suspend" window (to prevent an early
  wakeup during registration).
- @Frame(f) layout = { LLVM frame buffer, awaiter, result, frontend state }: awaiter/result are
  frontend fields outside the buffer and do not conflict with LLVM spills.

## Experiment 06: child frame automatically nested in the parent frame (frame chain = logical stack)

```zig
suspend fn parent() void {
    var cf: ChildFrame = .{...};     // child frame = local var of the parent coroutine
    const h = child(&cf.buffer, ...);
    while (!h.done()) { resume h; suspend; }
    log("{}", cf.result);            // cf used after suspend -> lives across suspend point
}
```

Direct evidence after splitting:

```llvm
%parent.ramp.Frame = type { ptr, ptr, ptr, i1, %ChildFrame }
;                           ^ resume fn ^ destroy fn ^ child.hdl spill ^ index ^ child frame embedded
```

Conclusions:
- The callee's frame memory = the caller's local var; that local lives across the caller's suspend
  point -> LLVM def-use analysis automatically promotes the entire child frame into the parent frame,
  **with no frontend work**.
- The parent frame's `coro.size` automatically includes the nested child frame size (total size =
  compile-time constant).
- The driver holds only the root frame handle; **the whole task tree has only one allocation site**:
  lifetime closed within an ordinary function -> stack; event-loop background task -> one malloc per task.
- Limitation: static recursion (A->B->A) makes the frame size recurse infinitely at comptime -> needs
  a language-level rule.

## Optimization behavior (answer to performance questions)

Without inlining: resume = indirect call through a frame function pointer + index switch (same order
of overhead as the async ABI storing a resume pointer).

With O2 inlining (the common case where the frame does not escape): **the ramp inlines into the
caller, the frame lands directly on the caller stack, the index switch folds to direct branches, and
there are zero indirect calls**—the effect described in the "Avoiding Heap Allocations" document
(main becomes a handful of straight-line instructions) is reproduced in practice.

## LLVM version differences (must note when integrating with zig)

| Item | LLVM 20.1.2 (zig 0.15.2) | LLVM 21+ (this environment's 22.1.8) |
|---|---|---|
| `coro.end` return type | `i1` | **`void`** (changed in 21, and wording changed to "frame must not be accessed after this") |
| `coro.size`/`coro.align` | both `.i32`/`.i64` variants exist | same |
| `coro.id` arguments | `(i32 align, ptr, ptr, ptr)` | same |
| other switched intrinsics | unchanged | unchanged |

**Use 20.1.2's actual behavior when integrating** (re-verify the prototype IR with zig's libLLVM).

## Open questions (Zig-side design, not covered by the prototype)

1. `@Frame(T)` layout: storage buffer size = coro.size + align slack; Zig-owned state fields
   (awaiter chain, result, etc.) go after the buffer and do not overlap LLVM spills.
2. Read-back timing: Zig needs a compile-time mechanism for "generate size function -> run CoroSplit
   -> read back constants" (see the Zig 0.10 implementation).
3. Frame lifetime rule: unfinished frame leaves scope = compile error or automatic destroy (run defers)?
4. Recursion limit: direct recursion of value-type frames nests infinitely (comptime size explosion)
   -> needs a language-level rule.
5. Semantics of defers/errdefer at suspend points (which defers survive across suspend).
6. Exception path: Zig has no exceptions; the unwind branch of `coro.end` can take a simple path.
7. debug info: DWARF support for coroutine frames needs verification.

## Pipeline notes (LLVM 22)

```bash
# Coroutine passes only (note: in 22, coro-early/coro-cleanup are module passes)
opt -passes='coro-early,cgscc(coro-split),function(coro-elide),coro-cleanup' -S in.ll -o out.ll
# Full optimization pipeline (the default pipeline already includes coroutine passes)
opt -passes='default<O2>' -S in.ll -o out.ll
# Run
lli out.ll
```
