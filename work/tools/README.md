# work/tools

Tools for the compiler work. The build and test drivers live one level up (`work/*.sh`); this
directory holds the checks those drivers call, the libraries those checks share, and the one-off
tools that produced measurements and migrations the docs cite.

Nothing here is a second way to do something a driver already does: `docs/conventions.md` §2.5
names the one right tool per need.

## Checks the water line runs

| tool | purpose | run by |
|---|---|---|
| `check-reject-annotations.sh` | every `// error:` annotation of a `tests-reject/` case matches the first error the case actually gets | `run-reject.sh` |
| `check-pseudo-residue.sh` | the pass never hands a residual pseudo-instruction to the backend | `run-reject.sh` |
| `check-guard-coverage.sh` | every decline guard message is pinned by a case, or listed in `guard-coverage-allowlist.txt` with a reason | `run-reject.sh` |
| `check-zon-z-keywords.sh` | the ZON reader refuses `z_call`/`z_fn` with a message, never a panic (positive control included) | `run-reject.sh` |
| `check-duplicate-diagnostics.sh` | no reject log prints the same error line twice (one mistake, one diagnostic) | `run-reject.sh` |
| `check-ir-verifier.sh` | the LLVM verifier stays in the pipeline: `assertions_on` reads `true`, sits outside every `#if`, and gates both `VerifierPass()` sites | `run-reject.sh` |
| `check-build-config.sh` | the build-system stance holds: the mismatched `-Ddev=llvm_only -Denable-llvm=false` pair is rejected by name, `build/stage3.args` pins `llvm_only`, and `CMakeLists.txt` still declares that setting | `run-reject.sh` |
| `check-build-summary-default.sh` | the fork's `zig build` default holds: a successful plain build prints `Build Summary`, `--summary failures`/`none` stay silent, and `--help` no longer calls `failures` the default | `run-reject.sh` |
| `check-c-opt-flags.sh` | the C/C++ level mapping holds: every `zig cc -O<level>` reaches Clang as that level (`-O4` as `-O3`), and module modes map to ReleaseFast `-O3`, ReleaseSafe `-O2`, ReleaseSmall `-Os`, Debug `-O0` | `run-reject.sh` |
| `check-section-map.sh` | the navigation map at the top of `z_lower.zig` lists exactly the section banners, in order, with no duplicate or empty section | `run-reject.sh` |
| `audit-borrows.py` | value borrows in `z_lower.zig` do not outlive their storage (borrowed slices, views read after an append) | `run-reject.sh` |
| `check-zir-data-lockstep.py` | `Zir.Inst.Data` and `Data.FieldEnum` stay in lockstep (the ZIR cache safety tag) | `run-reject.sh` |
| `check-air-data-lockstep.py` | the AIR payload window table stays in lockstep with upstream's own statements about it | `run-reject.sh` |
| `check-walk-lockstep.py` | the operand walk in `z_lower.zig` visits what upstream liveness calls visible, and abstains by name where it does not | `run-reject.sh` |
| `check-body-container-lockstep.py` | the body containers the order check walks into are exactly the ones the emitter expands, plus the switch tags both its callers special-case | `run-reject.sh` |
| `check-tag-placement.py` | every tag the emitter gives an arm to is accounted for: a container, a tag it will not keep in a register, or a per-instruction decision recorded in the check itself | `run-reject.sh` |
| `check-terminator-arms.py` | `genBody`'s no-return arms stay split the way the terminator contract needs: the eleven that consult `zTerminatorFollowedByLabel` are still eleven, and the three that skip it are still the three that say why | `run-reject.sh` |
| `check-dispatch-shape.py` | an actor resumes through a switch over dense indexes, not through a computed address | `run-reject.sh` |
| `check-zverifier-teeth.sh` | each `verifyEmittedBody` refusal names its cause, and four planted mutations are rejected by name while the control compiles and runs | `run-reject.sh` |
| `check-delivery-ladder.py` | the delivery tiers stay reachable (station results, container slots, yield values) | `run-reject.sh` |
| `check-carrier-reach.py` | the loop-carried criteria stay reachable (spill sets, pseudo-instruction slots, allocs) | `run-reject.sh` |
| `check-operand-audit.py` | `ZIG_CO_AUDIT_AIR_OPERANDS` still runs, reports no disagreement, and renders the z tags that carry a value operand | `run-reject.sh` |
| `check-glossary-anchors.py` | every code anchor in `docs/glossary.md` still names a symbol that exists | `run-reject.sh` |
| `check-spec-refs.py` | a test comment states the constraint it relies on instead of a spec section number; the allowlist baseline is empty and only shrinks | `run-reject.sh` |
| `check-source-doc-refs.py` | a compiler comment states the rule instead of naming a file under `docs/`; silence on upstream files that cite upstream's own docs, since it matches the basenames this repo's `docs/` holds | `run-reject.sh` |
| `run-zig-source-ast.sh` | builds and runs the source index bridge; `test` feeds it its baseline fixture | `run-reject.sh` |
| `gen-shape-matrix.py` | generates the shape matrix, runs it, and classifies what the run found | `run-gen.sh` |

Run one directly as `python3 work/tools/<name>.py ...`, or `./work/tools/<name>.sh`; the drivers
pass the corpus or the log directory as arguments.

## Standalone verification

Not part of the water line: needs a Linux host with `qemu-*-static`, Node, `flock`, GNU
`find`/`timeout`, and `file` (plus `llvm-objdump`/`llvm-readelf` for the Mach-O/BPF checks).
A full run is 132 cases; `--quick` is 43. Run it after a compiler change that touches the LLVM
path, MachO linking, or target driver tables.

| tool | purpose | notes |
|---|---|---|
| `check-cross-targets.sh` | cross-compile capability matrix: Linux 10 architectures × gnu/musl × 4 modes under qemu, wasm32-wasi under Node, wasm32-freestanding, Windows 3 architectures, macOS aarch64/x86_64 (including the x86_64 GOT-load link pin), BPF `build-obj` | `--quick` for ReleaseSafe; `--suite`/`--filter` for a narrow rerun; refuses a stale stage3; logs under `work/log/run-cross-*` |
| `cross-target-probes/` | assertion-carrying `plain.zig` / `zprobe.zig` / `zprobe_bpf.zig` fixtures and the Node WASI runner | not a test corpus; used only by the matrix |

## Coroutine cost probes (standalone)

`tests-probe/coroutine-cost/` holds the task memory and resume cost instruments. The suite is not
part of the water line: its readings depend on the optimization level, several rows need `-lc` for
the libc baseline, and each probe takes its workload from arguments.

| tool | how to run | record |
|---|---|---|
| `run-coroutine-cost-probes.sh` | `[--slow] [keyword...]`; builds under `work/tmp/coroutine-cost/` and leaves the repository alone | the per-task memory and per-resume numbers, their method and their caveats: `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md` |

## Libraries

| library | used by |
|---|---|
| `source-stamp.sh` | `work/build.sh` and the run drivers (sourced, not executed) |
| `zig_source_ast_client.py`, `zig_source_ast*.zig` | `air_source_facts.py`, `check-air-data-lockstep.py`, `check-walk-lockstep.py`; the CLI is what `run-zig-source-ast.sh` builds |
| `air_source_facts.py`, `source_expr_facts.py` | the two lockstep checks above |
| `zfn_bodies.py` | `census-mixed-zfn.py`, `check-spawn-meta.py`, `rewrite-mixed-zfn.py` |
| `guard-coverage-allowlist.txt`, `spec-refs-allowlist.txt`, `testdata/` | `check-guard-coverage.sh`, `check-spec-refs.py`, the bridge's baseline fixture |

## One-off tools (kept as the record)

Not wired anywhere. Each one produced a measurement or a migration the docs cite, so it stays
reproducible rather than becoming a claim.

| tool | how to run | record |
|---|---|---|
| `gen-deep-shape.py` | `LEVELS {buried,top,plain} [--width W]` | the depth and wide-and-deep cost shapes: `docs/perf-baseline.md` §2.6, §2.10 |
| `gen-station-shape.py` | `STATIONS` | the station-dense cost shape (promoted probe: `tests-probe/perf-station-dense-100.zig`): §2.7, §2.8 |
| `frame-bytes-census.py` | `<run-dir>` from a run made with `ZIG_CO_ZFLAGS="--debug-log z_lower"` | frame group totals, demotion reasons, and the on-demand ratios (`local promotion: defs=… slots=…`, `spill promotion: defs=… slots=…`) and the
slot-reuse ceiling (`bytes - max_slot`, with `slots == frame_fields` and slot bytes == frame table
as exit conditions): `docs/sessions/2026-09-18-frame-bytes-and-no-segment.md`, `docs/discussions/2026-10-26-alloc-promotion-on-demand.md` §6.4 |
| `dead-decl-scan.py` | `<file> [--base <rev>]` | dead declarations after a retirement: the `PlantSurvey` case in `docs/archive/2026-10-18-review-report.md` |
| `fn-census.py` | `<file> [--top N \| --tsv]` | function sizes (own lines vs nested), growth and the `isLive` dead-method read: `docs/sessions/2026-10-23-zlower-size-census.md` |
| `short-comment-census.py` | `[file] [--list MIN MAX] [--from L --to L] [--stale-numbers]` | the comment blocks of five lines or fewer, per region, which the line-by-line reading never covered: `docs/archive/2026-10-28-zlower-review-ledger.md` D151 |
| `zlower-smell-census.py` | `[file] [--top N] [--min-jaccard F] [--width N]` | maintainability smells in one pass: size, arity, brace depth, line width, missing `///`, escape-hatch counts, and token-gram duplication: `docs/sessions/2026-10-24-zlower-smell-census.md` |
| `census-mixed-zfn.py` | `<dir>` | what sits inside mixed z_fn bodies: `docs/discussions/2026-09-14-d1-mixing-route.md` |
| `zcu-table-census.py` | `[--src work/zig-src/src] [--tsv]` | the writer/reader/lock matrix behind the z tables' doc comments, and the one precondition no doc stated: `docs/archive/2026-10-28-zlower-review-ledger.md` D120 |
| `gate-teeth-sweep.sh` | no arguments; needs `./zig` and, for the two log gates, a prior `./work/run-reject.sh` | each gate's red path: one doctored input per gate, asserted on exit code and wording, then reverted; the 13 gates that had no recorded evidence: `docs/archive/2026-10-28-zlower-review-ledger.md` D175 |
| `check-air-view-liveness.py` | `[file]` (default `z_lower.zig`) | the view read after an append that crashed under `-OReleaseFast`; currently 0, and cheap enough to become a gate if wanted |
| `check-spawn-meta.py` | `DIR [DIR...]` | the `@spawn` contract across a corpus; a candidate finder, so a hit needs the case compiled before it counts |
| `rename-identifiers.py` | `--file F --map old=new[,old=new...]`, then `--verify-sweep old[,old...] [--except PREFIX]` | identifier renames: word boundaries plus a round-trip proof per file, and a repository sweep that fails on any surviving occurrence, per `AGENTS.md` §6 |
| `rewrite-dispatch-to-switch.py` | stdin/stdout over pre-optimization IR | the indirect-branch versus switch-dispatch measurement: `docs/discussions/2026-09-19-indirectbr-vs-switch-dispatch.md` |
| `rewrite-mixed-zfn.py` | `<dir>...` | the spec 1.1 split of inherited mixed specimens (dry run first) |
| `apply-comment-map.py`, `comment-align.py`, `wrap-comments.py` | see each usage block | the English translation rounds: the comment table, its alignment, and column-limit wrapping |
| `zir-union-layout-probe.zig` | `./zig run --cache-dir work/tmp/tools-cache work/tools/zir-union-layout-probe.zig` | the hidden safety tag's offset and width, the premise §9 of `conventions.md` builds on; the byte dump includes uninitialized padding |
| `corpus-footprint.py` | `[RUN_DIR] [--root .]` | adds the task head and the allocator size class to a frame census and projects the head-8 layout: `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md` §2.3, §4.2 |
| `fetch-upstream-baseline.sh` | `[--check] [-- <path>...]` | the baseline the whole diff is measured against: clones the pinned `0.15.2` tag when missing, repairs the two silent prerequisites (`core.bare`, missing index), and prints the diff totals: `docs/upstream-diff-review.md` §0 |

## Retired

`census-demote-behind.py` was deleted once its reading entered
`docs/perf-baseline.md` §3; that row is the record now.
