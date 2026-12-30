# tests-probe -- probe staging area

Untriaged minimal repros, manual fixtures and measurement corpora live here.
`./work/run-probe.sh [kw...]` scans only top-level `tests-probe/*.zig`; subdirectories hold corpora
with their own drivers.

## Top-level probes

Timing probes (`./work/run-probe.sh -j8 perf-`):

| file | shape |
|---|---|
| `perf-wide-arms-400.zig`, `perf-wide-arms-400-ordinary.zig` | 400 arms sharing one condition; the `-ordinary` variant places the same shape outside the pass |
| `perf-wide-sequence-400.zig`, `perf-wide-sequence-400-ordinary.zig` | 400 sequential aggregates with a trailing suspension; the `-ordinary` variant is the ordinary counterpart |
| `perf-deep-100-buried.zig`, `perf-deep-100-top.zig`, `perf-deep-100-ordinary.zig` | 100 nested runtime `if`s; suspend point innermost, after the nest, or absent |
| `perf-suspend-point-dense-100.zig` | 100 suspend points in one loop |

Placement and load-sharing probes (`./work/run-probe.sh`; each header states its expected reading):

| group | files | shape |
|---|---|---|
| call-result placement/load | `zcall-result-*.zig` | `.stack`/`.frame`/`.direct` call results: readers, anchors, loops, branches, blocks and early exits |
| resume-value placement/load | `resume-value-*.zig` | direct/frame `@yield()` resume values: switch, loop, two yields, variable initialization, repeated readers, branches |
| shared-placement fixtures | `zdirect-one-reader-loop.zig`, `zparam-read-three-times.zig`, `zspill-one-reader-loop.zig`, `zspill-arm-and-join.zig` | preheader/body grouping for direct, parameter and spilled values |
| shape probes | `zcall-loop-reuse.zig`, `zcall-while-condition.zig` | a `zcall` site re-entered from a loop; a `zcall` in a `while` condition |
| direct-return chain | `zcall-result-chain-alias.zig` | `leaf -> middle -> outer` all `return zcall ...`; result pointer reaches `state.done` |
| frame-size fixture | `zero-local-frame-size.zig` | `frame-bytes:` for base, zero-sized local and `align(64)` local frames |
| parameter-load fixture | `param-load-natural-loop.zig` | stored parameters read in a non-suspending loop with runtime trip count |

## Subdirectories

| directory | entry point and contents |
|---|---|
| `coroutine-cost/` | `./work/run-coroutine-cost.sh`; task memory and resume cost probes |
| `cross-targets/` | `./work/run-cross-targets.sh`; cross-compilation probes for every supported target |
| `cross-module-inline/` | hand-run `./zig build-exe` commands in `README.md`; two-module inlining probes and readings |
| `import-this/` | hand-run `./zig build-exe` and `./zig test` commands in `README.md`; `@import("this")` fixtures |
| `multi-module-context/` | hand-run `./zig build-exe` command in `README.md`; two-module `ZContext` fixture |

`lib` is a symlink to `../tests/lib`, so probes import the same helpers from their own module root.

## Triage flow

Run `./work/run-probe.sh <keyword>` and record the verdict. A `PASS` with a checked value moves to
`tests/` with strict assertions; a graceful reject moves to `tests-reject/` with a `// error:`
annotation; a wrong value or crash is booked in `tests-bug/`; an obsolete probe is deleted. Each
disposition removes the probe from this directory. The full booking and disposition contract is in
`docs/workflow.md` §4.
