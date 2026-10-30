# work/tools

Tools for the compiler work. The build and test drivers live one level up (`work/*.sh`); this
directory holds the checks those drivers call, the libraries those checks share, and the one-off
tools that produced measurements and migrations the docs cite.

Nothing here is a second way to do something a driver already does: `docs/conventions.md` §2.5
names the one right tool per need.

## Checks the water line runs

| tool | purpose | run by |
|---|---|---|
| `check-reject-annotations.sh` | every `// error:` annotation of a `tests-reject/` case matches the first error the case actually gets | `gates.sh` |
| `check-pseudo-residue.sh` | the pass never hands a residual pseudo-instruction to the backend | `gates.sh` |
| `check-guard-coverage.sh` | every decline guard message is pinned by a case, or listed in `guard-coverage-allowlist.txt` with a reason | `gates.sh` |
| `check-zon-z-keywords.sh` | the ZON reader refuses `zcall`/`zfn` with a message, never a panic (positive control included) | `gates.sh` |
| `check-repo-layout.py` | the root is upstream's tree plus the fork's entries: every `*-upstream` copy equals the baseline byte for byte and mode for mode, no `*-upstream` names anything upstream lacks, `.gitignore` still starts with upstream's lines, and nothing is tracked under the retired `work/zig-src/` | `gates.sh` |
| `check-duplicate-diagnostics.sh` | no reject log prints the same error line twice (one mistake, one diagnostic) | `gates.sh` |
| `check-ir-verifier.sh` | the LLVM verifier stays in the pipeline: `assertions_on` reads `true`, sits outside every `#if`, and gates both `VerifierPass()` sites | `gates.sh` |
| `check-build-config.sh` | the build-system stance holds: the mismatched `-Ddev=llvm_only -Denable-llvm=false` pair is rejected by name, `build/stage3.args` pins `llvm_only`, and `CMakeLists.txt` still declares that setting | `gates.sh` |
| `check-build-summary-default.sh` | the fork's `zig build` default holds: a successful plain build prints `Build Summary`, `--summary failures`/`none` stay silent, and `--help` no longer calls `failures` the default | `gates.sh` |
| `check-c-opt-flags.sh` | the C/C++ level mapping holds: every `zig cc -O<level>` reaches Clang as that level (`-O4` as `-O3`), and module modes map to ReleaseFast `-O3`, ReleaseSafe `-O2`, ReleaseSmall `-Os`, Debug `-O0` | `gates.sh` |
| `check-section-map.sh` | the navigation map at the top of `z_lowering.zig` lists exactly the section banners, in order, with no duplicate or empty section | `gates.sh` |
| `audit-borrows.py` | value borrows in `z_lowering.zig` do not outlive their storage (borrowed slices, views read after an append) | `gates.sh` |
| `check-zir-data-lockstep.py` | `Zir.Inst.Data` and `Data.FieldEnum` stay in lockstep (the ZIR cache safety tag) | `gates.sh` |
| `check-air-data-lockstep.py` | the AIR payload window table stays in lockstep with upstream's own statements about it | `gates.sh` |
| `check-walk-lockstep.py` | the operand walk in `z_lowering.zig` visits what upstream liveness calls visible, and abstains by name where it does not | `gates.sh` |
| `check-body-container-lockstep.py` | the body containers the order check walks into are exactly the ones the emitter expands, plus the switch tags both its callers special-case | `gates.sh` |
| `check-tag-placement.py` | every tag the emitter gives an arm to is accounted for: a container, a tag it will not keep in a register, or a per-instruction decision recorded in the check itself | `gates.sh` |
| `check-terminator-arms.py` | `genBody`'s no-return arms stay split the way the terminator contract needs: the eleven that consult `zTerminatorFollowedByLabel` are still eleven, and the three that skip it are still the three that say why | `gates.sh` |
| `check-dispatch-shape.py` | a lowered zfn resumes through a switch over dense indexes, not through a computed address | `gates.sh` |
| `check-zverifier-teeth.sh` | each `checkEmittedBody` refusal names its cause, and four planted mutations are rejected by name while the control compiles and runs | `gates.sh` |
| `check-delivery-ladder.py` | the delivery tiers stay reachable (call results, container slots, yield values) | `gates.sh` |
| `check-carrier-reach.py` | the loop-carried criteria stay reachable (spill sets, pseudo-instruction slots, allocs) | `gates.sh` |
| `check-operand-audit.py` | `ZIG_CO_AUDIT_AIR_OPERANDS` still runs, reports no disagreement, and renders the z tags that carry a value operand | `gates.sh` |
| `check-glossary-anchors.py` | every code anchor in `docs/glossary.md` still names a symbol that exists | `gates.sh` |
| `check-spec-refs.py` | a test comment states the constraint it relies on instead of a spec section number; the allowlist baseline is empty and only shrinks | `gates.sh` |
| `check-source-doc-refs.py` | a compiler comment states the rule instead of naming a file under `docs/`; silence on upstream files that cite upstream's own docs, since it matches the basenames this repo's `docs/` holds | `gates.sh` |
| `run-zig-source-ast.sh` | builds and runs the source index bridge; `test` feeds it its baseline fixture | `gates.sh` |
| `shape-matrix.py` | generates the shape matrix (12 call-site shapes x 13 result types), runs it through the engine, and asserts every legal program passes; a cell that stops passing is a regression | `run-shape.sh` |

Run one directly as `python3 work/tools/<name>.py ...`, or `./work/tools/<name>.sh`; the drivers
pass the corpus or the log directory as arguments.

`gates.sh` runs all of them. Three read the reject matrix's transcript
(`check-reject-annotations.sh`, `check-duplicate-diagnostics.sh`, `check-pseudo-residue.sh`), so they
need a `./work/run-reject.sh` first: without one they report SKIP and `gates.sh` exits 2 rather than
certifying a tree it could not check.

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

| tool | how to run | produces |
|---|---|---|
| `run-coroutine-cost-probes.sh` | `[--slow] [keyword...]`; builds under `work/tmp/coroutine-cost/` and leaves the repository alone | the per-task memory and per-resume numbers, their method and their caveats |

## Libraries

| library | used by |
|---|---|
| `source-stamp.sh` | `work/build.sh` and the run drivers (sourced, not executed) |
| `lib/log-run.sh` | every entry point that writes a run directory: `run.sh`, `run-unit.sh`, `check-cross-targets.sh` (sourced; the one implementation of the `work/log` layout contract, docs/conventions.md §4.1) |
| `zig_source_ast_client.py`, `zig_source_ast*.zig` | `air_source_facts.py`, `check-air-data-lockstep.py`, `check-walk-lockstep.py`; the CLI is what `run-zig-source-ast.sh` builds |
| `air_source_facts.py`, `source_expr_facts.py` | the two lockstep checks above |
| `zfn_bodies.py` | `census-mixed-zfn.py`, `check-spawn-meta.py`, `rewrite-mixed-zfn.py` |
| `guard-coverage-allowlist.txt`, `spec-refs-allowlist.txt`, `testdata/` | `check-guard-coverage.sh`, `check-spec-refs.py`, the bridge's baseline fixture |

## One-off tools

Not wired anywhere. Each produced a measurement or a migration that a document cites by tool name,
so the number can be re-derived instead of taken on faith.

| tool | how to run | produced |
|---|---|---|
| `gen-deep-shape.py` | `LEVELS {buried,top,plain} [--width W]` | the depth and wide-and-deep cost shapes |
| `gen-suspend-point-shape.py` | `SUSPEND_POINTS` | the suspend-point-dense cost shape (promoted as `tests-probe/perf-suspend-point-dense-100.zig`) |
| `frame-bytes-census.py` | `<run-dir>` from a run made with `ZIG_CO_ZFLAGS="--debug-log z_lowering"` | frame group totals, demotion reasons, the on-demand ratios (`body slot placement: candidates=… placed=…`, `spill placement: candidates=… placed=…`) and the slot-reuse ceiling (`bytes - largest_bytes`; exits on `placed == frame_fields` or slot bytes disagreeing with the frame table) |
| `dead-decl-scan.py` | `<file> [--base <rev>]` | dead declarations after a retirement (the `PlantSurvey` case) |
| `fn-census.py` | `<file> [--top N \| --tsv]` | function sizes (own lines vs nested), growth, and the `isLive` dead-method read |
| `short-comment-census.py` | `[file] [--list MIN MAX] [--from L --to L] [--stale-numbers]` | the comment blocks of five lines or fewer, per region |
| `z-lowering-smell-census.py` | `[file] [--top N] [--min-jaccard F] [--width N]` | maintainability smells in one pass: size, arity, brace depth, line width, missing `///`, escape-hatch counts, token-gram duplication |
| `census-mixed-zfn.py` | `<dir>` | what sits inside mixed zfn bodies |
| `zcu-table-census.py` | `[--src src] [--tsv]` | the writer/reader/lock matrix behind the z tables' doc comments, and the precondition none of them stated |
| `gate-teeth-sweep.sh` | no arguments; needs `./zig` and, for the two log gates, a prior `./work/run-reject.sh` | each gate's red path: one doctored input per gate, asserted on exit code and wording, then reverted |
| `check-air-view-liveness.py` | `[file]` (default `z_lowering.zig`) | the view read after an append that crashed under `-OReleaseFast`; currently 0, cheap enough to become a gate |
| `check-spawn-meta.py` | `DIR [DIR...]` | the `@spawn` contract across a corpus; a candidate finder, so a hit needs the case compiled before it counts |
| `rename-identifiers.py` | `--file F --map old=new[,old=new...] [--scope-lines START:END] [--allow-merge]`, then `--verify-sweep old[,old...] [--except PREFIX]` | identifier renames with word boundaries and a round-trip proof per file, plus a repository sweep that fails on any survivor; a line scope renames one binding without touching a same-named binding elsewhere; a merge folds several spellings of one concept into an existing name, proved by canonical form and occurrence accounting |
| `rewrite-dispatch-to-switch.py` | stdin/stdout over pre-optimization IR | the indirect-branch versus switch-dispatch measurement |
| `rewrite-mixed-zfn.py` | `<dir>...` | the spec 1.1 split of inherited mixed specimens (dry run first) |
| `apply-comment-map.py`, `comment-align.py`, `wrap-comments.py` | see each usage block | the English translation rounds: the comment table, its alignment, column-limit wrapping |
| `zir-union-layout-probe.zig` | `./zig run --cache-dir work/tmp/tools-cache work/tools/zir-union-layout-probe.zig` | the hidden safety tag's offset and width, the premise the ZIR lockstep invariant builds on (the byte dump includes uninitialized padding) |
| `corpus-footprint.py` | `[RUN_DIR] [--root .]` | the task head and the allocator size class added to a frame census, plus the head-8 layout projection |
| `fetch-upstream-baseline.sh` | `[--check] [-- <path>...]` | the baseline the whole diff is measured against: clones the pinned `0.15.2` tag when missing, repairs the two silent prerequisites (`core.bare`, missing index), and prints the diff totals |

## Retired

`census-demote-behind.py` was deleted once its demotion census became a fixed reading in the
performance baseline; that row is the record now.
